#nullable enable
// CANONR-1031 (child 1/6 of CANONR-0937): non-locking, read-only pure-.NET portfolio inbox scanner.
// Opens every file with FileShare.ReadWrite | FileShare.Delete. Zero WPF, zero network, zero writes.
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Modern.InboxQuiz
{
    public sealed class InboxQuizScanner
    {
        private const string DefaultSpecsDir = "PLAN";
        private const string DefaultJournalPath = "PLAN/spec-catalog.jsonl";
        private const string DefaultTicketIdPattern = @"^[A-Za-z][A-Za-z0-9_-]*\d[A-Za-z0-9_-]*$";
        private const double IdleLiftGraceSeconds = 60.0;
        private const int DefaultIdleThreshold = 2;
        private const RegexOptions Inv = RegexOptions.CultureInvariant | RegexOptions.Compiled;

        private static readonly HashSet<string> FinishedStatuses = new HashSet<string>(new[] { "Implemented", "Verified", "Archived" }, StringComparer.Ordinal);
        private static readonly HashSet<string> IdleNeutralOutcomes = new HashSet<string>(new[] { "limit-hit", "claim-lost-before-launch", "launch-failed", "idle-stall", "self-yield", "drift-requeue", "cross-audit-pass", "cross-audit-bounce" }, StringComparer.Ordinal);
        private static readonly HashSet<string> DefaultIdleOutcomes = new HashSet<string>(new[] { "ok", "timeout", "ceiling-hit", "claim-lost", "no-progress", "no-progress-or-claim-lost" }, StringComparer.Ordinal);
        private static readonly HashSet<string> RepeatParkStatuses = new HashSet<string>(new[] { "BlockQuestions", "BlockExternal", "BlockByOtherTask" }, StringComparer.Ordinal);

        private static readonly Regex IdPrefixRegex = new Regex(@"^(.*?[^\d])\d+$", Inv);
        private static readonly Regex QueueRowRegex = new Regex(@"^(?<repo>[a-z][a-z0-9-]*)(?::(?<id>\*|[^\s:#_]+)(?:_[^\s#]*)?)?$", Inv);
        private static readonly Regex QueueHeaderRegex = new Regex(@"^ticket\s+changed\s+status$", Inv);
        private static readonly Regex OwnerHashSkipLineRegex = new Regex(@"^(?:\*\*Status:\*\*|\*\*Status note:\*\*|\*\*Updated:\*\*|Updated:|\*\*Complexity:\*\*|<!--\s*BlockQuestions entered:.*-->$|[ \t]*-\s+Blocks:\s)", Inv);
        private static readonly Regex OpenDoLineStripRegex = new Regex(@"^(?<text>.+?)(?:\s+\((?:requires a current done or dropped mark in Owner inputs|deferred to a later attended run[^)]*)\))?$", Inv);

        private readonly Func<DateTimeOffset> _clockUtc;
        public InboxQuizScanner(Func<DateTimeOffset>? clockUtc = null) { _clockUtc = clockUtc ?? (() => DateTimeOffset.UtcNow); }

        public InboxWorkbenchSnapshot Scan(string portfolioRoot, InboxFilterCriteria? filter = null)
        {
            InboxFilterCriteria activeFilter = filter ?? new InboxFilterCriteria();
            DateTimeOffset nowUtc = _clockUtc();
            string todayLocal = nowUtc.ToLocalTime().ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

            if (string.IsNullOrWhiteSpace(portfolioRoot) || !Directory.Exists(portfolioRoot))
            {
                return new InboxWorkbenchSnapshot
                {
                    PortfolioRoot = portfolioRoot ?? string.Empty, CapturedAtUtc = nowUtc, AppliedFilter = activeFilter,
                    SkippedRepos = string.IsNullOrWhiteSpace(portfolioRoot) ? Array.Empty<string>() : new[] { portfolioRoot },
                };
            }

            string fullRoot = Path.GetFullPath(portfolioRoot);
            var skippedRepos = new List<string>();
            List<RepoRecord> repos = ReadRegistryRepos(fullRoot);
            Dictionary<string, string> deferredFingerprints = ReadDeferredOwnerActions(fullRoot);
            Dictionary<string, QuarantineEntry> quarantineByKey = ReadQuarantineEntries(fullRoot, out Dictionary<string, DateTime> releasedCutoffs);
            Dictionary<string, string> activeDropsByKey = ReadActiveDrops(fullRoot);
            HashSet<string> queueHeldTickets = ReadQueueHeldTickets(fullRoot);

            var allTickets = new Dictionary<string, TicketRecord>(StringComparer.Ordinal);
            var idAliasesByRepo = new Dictionary<string, Dictionary<string, string>>(StringComparer.Ordinal);
            var idPrefixes = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var repoByKey = new Dictionary<string, RepoRecord>(StringComparer.Ordinal);

            foreach (RepoRecord repo in repos)
            {
                repoByKey[repo.Key] = repo;
                if (string.IsNullOrWhiteSpace(repo.Path) || !Directory.Exists(repo.Path)) { skippedRepos.Add($"{repo.Key} - folder missing"); continue; }
                ReadRepoProfile(repo);
                ReadRepoCanon(repo);
                repo.BuildHintPath = ReadBuildHintPath(repo.Path);

                string ledgerPath = ResolveRepoRelativePath(repo.Path, repo.JournalPath);
                if (!File.Exists(ledgerPath)) { skippedRepos.Add($"{repo.Key} - ledger missing"); continue; }

                foreach (TicketRecord t in ReadLedgerRows(repo, ledgerPath))
                {
                    allTickets[t.Ref] = t;
                    Match pm = IdPrefixRegex.Match(t.Id);
                    if (pm.Success && !string.IsNullOrEmpty(pm.Groups[1].Value)) idPrefixes.Add(pm.Groups[1].Value);
                    if (t.FormerIds.Count > 0)
                    {
                        if (!idAliasesByRepo.TryGetValue(repo.Key, out Dictionary<string, string>? map)) idAliasesByRepo[repo.Key] = map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                        foreach (string fid in t.FormerIds) if (!string.IsNullOrWhiteSpace(fid)) map[fid] = t.Id;
                    }
                }
            }

            string[] prefixArray = idPrefixes.ToArray();
            var specLinesCache = new Dictionary<string, string[]>(StringComparer.OrdinalIgnoreCase);
            string[] GetSpecLines(TicketRecord t)
            {
                if (string.IsNullOrWhiteSpace(t.SpecPath)) return Array.Empty<string>();
                if (!specLinesCache.TryGetValue(t.SpecPath, out string[]? cached)) specLinesCache[t.SpecPath] = cached = ReadSharedLinesOrEmpty(t.SpecPath);
                return cached;
            }

            var blockedBy = new Dictionary<string, List<string>>(StringComparer.Ordinal);
            foreach (TicketRecord t in allTickets.Values)
            {
                if (t.Status != "BlockByOtherTask") continue;
                string specText = string.Join("\n", GetSpecLines(t));
                Regex idRegex = repoByKey.TryGetValue(t.RepoKey, out RepoRecord? rr) ? rr.TicketIdRegex : new Regex(DefaultTicketIdPattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
                var openBlockers = new HashSet<string>(StringComparer.Ordinal);
                foreach ((string bRepo, string bId) in InboxQuizSpecParser.ExtractBlockerRefs(t.RepoKey, t.Id, t.FormerIds, specText, t.StatusNote, idRegex))
                {
                    string bRef = $"{bRepo}:{ResolveAlias(idAliasesByRepo, bRepo, bId)}";
                    if (bRef != t.Ref && allTickets.TryGetValue(bRef, out TicketRecord? blocker) && !FinishedStatuses.Contains(blocker.Status)) openBlockers.Add(bRef);
                }
                blockedBy[t.Ref] = openBlockers.ToList();
            }

            string[] ComputeFreedInclSelf(IEnumerable<string> seeds)
            {
                var freed = new HashSet<string>(seeds.Where(s => !string.IsNullOrEmpty(s)), StringComparer.Ordinal);
                bool grew;
                do
                {
                    grew = false;
                    foreach (KeyValuePair<string, List<string>> kv in blockedBy)
                    {
                        if (freed.Contains(kv.Key) || kv.Value.Count == 0) continue;
                        if (kv.Value.All(freed.Contains)) { freed.Add(kv.Key); grew = true; }
                    }
                }
                while (grew);
                return freed.OrderBy(x => x, StringComparer.OrdinalIgnoreCase).ToArray();
            }

            string[] ComputeDownstream(IEnumerable<string> seeds)
            {
                var seedSet = new HashSet<string>(seeds.Where(s => !string.IsNullOrEmpty(s)), StringComparer.Ordinal);
                return ComputeFreedInclSelf(seedSet).Where(r => !seedSet.Contains(r)).ToArray();
            }

            var specApprovals = new List<SpecApprovalCardItem>();
            var questionBuckets = new Dictionary<string, QuestionGroupBuilder>(StringComparer.Ordinal);
            var ownerActionItems = new List<OwnerActionItem>();
            var manualTests = new List<ManualDeviceTestItem>();
            var externalWaits = new List<ExternalWaitItem>();
            var stalledTickets = new List<StalledTicketItem>();
            var idleMapByRepo = new Dictionary<string, Dictionary<string, IdleSeries>>(StringComparer.Ordinal);
            int totalDeferredOwner = 0;

            foreach (TicketRecord t in allTickets.Values)
            {
                RepoRecord repo = repoByKey[t.RepoKey];
                string[] lines = FinishedStatuses.Contains(t.Status) ? Array.Empty<string>() : GetSpecLines(t);
                double ageDays = t.UpdatedAtUtc.HasValue ? Math.Max(0.0, (nowUtc - t.UpdatedAtUtc.Value).TotalDays) : 0.0;
                string displayTitle = !string.IsNullOrWhiteSpace(t.Title) ? t.Title : t.Name;

                if (t.Status == "BlockQuestions")
                {
                    ParsedOpenQuizSources src = InboxQuizSpecParser.ParseOpenQuizSources(t.StatusNote, t.UpdatedRaw, lines, includeCurrentBlock: true);
                    string[] chain = ComputeDownstream(new[] { t.Ref });

                    // Spec Approvals: strictly per-ticket (NEVER merged). Prefer BlockApprovals so rich 6-line sub-bullets win over note summaries.
                    var seenApprovals = new HashSet<string>(StringComparer.Ordinal);
                    var approvalEntries = new List<(string Text, ParsedApprovalSummary? Detail)>();
                    for (int ai = 0; ai < src.BlockApprovals.Count; ai++)
                    {
                        string flat = InboxQuizSpecParser.FlattenText(src.BlockApprovals[ai]);
                        if (!string.IsNullOrEmpty(flat) && seenApprovals.Add(InboxQuizSpecParser.ComputeShareKey(flat, prefixArray)))
                            approvalEntries.Add((flat, ai < src.BlockApprovalDetails.Count ? src.BlockApprovalDetails[ai] : null));
                    }
                    foreach (string ap in src.OwnerApprovals.Concat(src.NoteApprovals))
                    {
                        string flat = InboxQuizSpecParser.FlattenText(ap);
                        if (!string.IsNullOrEmpty(flat) && seenApprovals.Add(InboxQuizSpecParser.ComputeShareKey(flat, prefixArray)))
                            approvalEntries.Add((flat, null));
                    }
                    foreach ((string apText, ParsedApprovalSummary? blockDetail) in approvalEntries)
                    {
                        ParsedApprovalSummary card = InboxQuizSpecParser.ExtractApprovalSixLineCard(lines, blockDetail, apText);
                        specApprovals.Add(new SpecApprovalCardItem
                        {
                            Repo = t.RepoKey, TicketId = t.Id, TicketRef = t.Ref, Title = displayTitle, SpecPath = t.SpecPath, FullMarkdownPath = t.SpecPath,
                            SummaryLine = card.SummaryLine, WhatItIs = card.WhatItIs, WhoNeedsIt = card.WhoNeedsIt, WhatUserWillSee = card.WhatUserWillSee,
                            NotIncluded = card.NotIncluded, SizeAndRisk = card.SizeAndRisk, OpenChoices = card.OpenChoices,
                            UpdatedAtUtc = t.UpdatedAtUtc, AgeDays = ageDays, Priority = t.Priority, FreesCount = chain.Length, UnblockChain = chain,
                            StatusNote = t.StatusNote, QuestionBlockState = src.BlockState,
                        });
                    }

                    // Interactive Questions: grouped across tickets/repos via ComputeShareKey.
                    var optionMap = new Dictionary<string, IReadOnlyList<QuizQuestionOption>>(StringComparer.Ordinal);
                    foreach (ParsedBlockQuestion bq in src.BlockQuestionDetails)
                    {
                        string qk = InboxQuizSpecParser.ComputeShareKey(bq.Text, prefixArray);
                        if (!optionMap.ContainsKey(qk) && bq.Options.Count > 0) optionMap[qk] = bq.Options;
                    }
                    var seenTicketQ = new HashSet<string>(StringComparer.Ordinal);
                    foreach (string rawQ in src.NoteQuestions.Concat(src.BlockQuestions))
                    {
                        string flatQ = InboxQuizSpecParser.FlattenText(rawQ);
                        if (string.IsNullOrEmpty(flatQ)) continue;
                        string shareKey = InboxQuizSpecParser.ComputeShareKey(flatQ, prefixArray);
                        if (!seenTicketQ.Add(shareKey)) continue;
                        var qItem = new QuizQuestionItem
                        {
                            Repo = t.RepoKey, TicketId = t.Id, TicketRef = t.Ref, Title = displayTitle, SpecPath = t.SpecPath,
                            QuestionText = flatQ, ShareKey = shareKey,
                            Options = optionMap.TryGetValue(shareKey, out IReadOnlyList<QuizQuestionOption>? opts) ? opts : Array.Empty<QuizQuestionOption>(),
                            UpdatedAtUtc = t.UpdatedAtUtc, AgeDays = ageDays, Priority = t.Priority, FreesCount = chain.Length, UnblockChain = chain, BlockState = src.BlockState,
                        };
                        if (!questionBuckets.TryGetValue(shareKey, out QuestionGroupBuilder? builder)) questionBuckets[shareKey] = builder = new QuestionGroupBuilder(shareKey, flatQ);
                        builder.Add(qItem);
                    }

                    CollectOwnerActionItem(t, src, prefixArray, todayLocal, ageDays, displayTitle, deferredFingerprints, ComputeFreedInclSelf, ComputeDownstream, ownerActionItems, ref totalDeferredOwner);
                }
                else if (t.Status == "BlockExternal")
                {
                    ParsedOpenQuizSources src = InboxQuizSpecParser.ParseOpenQuizSources(t.StatusNote, t.UpdatedRaw, lines, includeCurrentBlock: true);
                    CollectOwnerActionItem(t, src, prefixArray, todayLocal, ageDays, displayTitle, deferredFingerprints, ComputeFreedInclSelf, ComputeDownstream, ownerActionItems, ref totalDeferredOwner);
                    string[] chain = ComputeDownstream(new[] { t.Ref });
                    externalWaits.Add(new ExternalWaitItem
                    {
                        Repo = t.RepoKey, TicketId = t.Id, TicketRef = t.Ref, Title = displayTitle, SpecPath = t.SpecPath, StatusNote = t.StatusNote,
                        Targets = InboxQuizSpecParser.ParseExternalTargets(t.StatusNote, repo.Channels),
                        UpdatedAtUtc = t.UpdatedAtUtc, AgeDays = ageDays, Priority = t.Priority, FreesCount = chain.Length, UnblockChain = chain,
                    });
                }
                else if (t.Status == "BlockNeedUserTest")
                {
                    IReadOnlyList<string> checks = InboxQuizSpecParser.ParseDeviceChecks(lines);
                    string[] chain = ComputeDownstream(new[] { t.Ref });
                    manualTests.Add(new ManualDeviceTestItem
                    {
                        Repo = t.RepoKey, TicketId = t.Id, TicketRef = t.Ref, Title = displayTitle, SpecPath = t.SpecPath,
                        Platform = InboxQuizSpecParser.InferManualTestPlatform(repo.CanonOverlays, checks, displayTitle),
                        DeviceChecks = checks.Count > 0 ? checks : new[] { $"no device check recorded ({t.Ref})" },
                        UpdatedAtUtc = t.UpdatedAtUtc, Priority = t.Priority, AgeDays = ageDays, FreesCount = chain.Length, UnblockChain = chain, BuildHintPath = repo.BuildHintPath,
                    });
                }

                if (!FinishedStatuses.Contains(t.Status))
                {
                    StalledTicketItem? stalled = DetectStalledTicket(t, repo, displayTitle, ageDays, quarantineByKey, releasedCutoffs, activeDropsByKey, queueHeldTickets, idleMapByRepo, ComputeDownstream);
                    if (stalled != null) stalledTickets.Add(stalled);
                }
            }

            var questionGroups = questionBuckets.Values.Select(b =>
            {
                string[] affected = b.Items.Select(i => i.TicketRef).Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(r => r, StringComparer.OrdinalIgnoreCase).ToArray();
                string[] groupChain = ComputeDownstream(affected);
                return new SharedQuizQuestionGroup
                {
                    ShareKey = b.ShareKey, QuestionText = b.QuestionText, Options = b.BestOptions, AffectedTickets = affected, Items = b.Items.ToArray(),
                    MaxPriority = b.Items.Count > 0 ? b.Items.Max(i => i.Priority) : 0,
                    OldestUtc = b.Items.Where(i => i.UpdatedAtUtc.HasValue).Select(i => i.UpdatedAtUtc).OrderBy(d => d).FirstOrDefault(),
                    MaxAgeDays = b.Items.Count > 0 ? b.Items.Max(i => i.AgeDays) : 0.0,
                    TotalFreesCount = groupChain.Length, UnblockChain = groupChain,
                };
            }).ToList();

            var filteredApprovals = SortItems(
                specApprovals.Where(a => MatchesFilter(activeFilter, a.Repo, a.AgeDays, a.Priority, a.TicketRef, a.Title, a.SummaryLine, a.StatusNote)),
                activeFilter.SortMode, x => x.FreesCount, x => x.Priority, x => x.AgeDays, x => x.Repo, x => x.TicketRef).ToList();

            var filteredQuestions = SortQuestions(questionGroups.Where(g =>
            {
                if (!string.IsNullOrWhiteSpace(activeFilter.ProjectKey) && !g.Items.Any(i => string.Equals(i.Repo, activeFilter.ProjectKey.Trim(), StringComparison.OrdinalIgnoreCase))) return false;
                if (!MatchesAge(activeFilter, g.MaxAgeDays)) return false;
                if (activeFilter.MinPriority.HasValue && g.MaxPriority < activeFilter.MinPriority.Value) return false;
                if (!string.IsNullOrWhiteSpace(activeFilter.SearchText))
                {
                    string q = activeFilter.SearchText.Trim();
                    if (!g.QuestionText.Contains(q, StringComparison.OrdinalIgnoreCase) && !g.AffectedTickets.Any(r => r.Contains(q, StringComparison.OrdinalIgnoreCase)) && !g.Items.Any(i => i.Title.Contains(q, StringComparison.OrdinalIgnoreCase))) return false;
                }
                return true;
            }), activeFilter.SortMode).ToList();

            var filteredOwnerItems = ownerActionItems.Where(o =>
                (!o.IsDeferred || activeFilter.IncludeDeferredOwnerActions) &&
                (!o.IsNotYetDue || activeFilter.IncludeNotYetDueOwnerActions) &&
                MatchesFilter(activeFilter, o.Repo, o.AgeDays, o.Priority, o.TicketRef, o.Title, string.Join(" ", o.ActionTexts), o.StatusNote)).ToList();

            var ownerSittings = BuildOwnerSittings(filteredOwnerItems, activeFilter.SortMode);
            var filteredManualTests = SortItems(
                manualTests.Where(m => (activeFilter.Platform == ManualTestPlatform.All || m.Platform == activeFilter.Platform) &&
                    MatchesFilter(activeFilter, m.Repo, m.AgeDays, m.Priority, m.TicketRef, m.Title, string.Join(" ", m.DeviceChecks), m.Platform.ToString())),
                activeFilter.SortMode, x => x.FreesCount, x => x.Priority, x => x.AgeDays, x => x.Repo, x => x.TicketRef).ToList();
            var filteredExternal = SortItems(
                externalWaits.Where(e => MatchesFilter(activeFilter, e.Repo, e.AgeDays, e.Priority, e.TicketRef, e.Title, string.Join(" ", e.Targets.Select(tg => tg.Ref)), e.StatusNote)),
                activeFilter.SortMode, x => x.FreesCount, x => x.Priority, x => x.AgeDays, x => x.Repo, x => x.TicketRef).ToList();
            var filteredStalled = SortItems(
                stalledTickets.Where(s => MatchesFilter(activeFilter, s.Repo, s.AgeDays, s.Priority, s.TicketRef, s.Title, s.Reason, s.StallKind.ToString())),
                activeFilter.SortMode, x => x.FreesCount, x => x.Priority, x => x.AgeDays, x => x.Repo, x => x.TicketRef).ToList();

            return new InboxWorkbenchSnapshot
            {
                PortfolioRoot = fullRoot, CapturedAtUtc = nowUtc, AppliedFilter = activeFilter,
                AvailableProjects = repos.Select(r => r.Key).Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(k => k, StringComparer.OrdinalIgnoreCase).ToArray(),
                SkippedRepos = skippedRepos,
                Counts = new InboxTabCounts
                {
                    SpecApprovals = filteredApprovals.Count, Questions = filteredQuestions.Count,
                    QuestionTickets = filteredQuestions.SelectMany(g => g.AffectedTickets).Distinct(StringComparer.OrdinalIgnoreCase).Count(),
                    OwnerActions = filteredOwnerItems.Count(o => !o.IsDeferred), DeferredOwnerActions = totalDeferredOwner,
                    ManualTests = filteredManualTests.Count, ExternalWaits = filteredExternal.Count, StalledTickets = filteredStalled.Count,
                },
                SpecApprovals = filteredApprovals, QuestionGroups = filteredQuestions, OwnerSittings = ownerSittings,
                ManualTests = filteredManualTests, ExternalWaits = filteredExternal, StalledTickets = filteredStalled,
            };
        }

        private static void CollectOwnerActionItem(TicketRecord t, ParsedOpenQuizSources src, string[] idPrefixes, string todayLocal, double ageDays, string displayTitle,
            Dictionary<string, string> deferredFingerprints, Func<IEnumerable<string>, string[]> computeFreedInclSelf, Func<IEnumerable<string>, string[]> computeDownstream,
            List<OwnerActionItem> target, ref int totalDeferred)
        {
            var seen = new HashSet<string>(StringComparer.Ordinal);
            var ownerActs = new List<string>();
            string firstOwnerWhy = string.Empty;
            bool hasAgentAct = false;

            foreach (string raw in src.OwnerActions.Concat(src.NoteActions).Concat(src.DeferredActions).Concat(src.BlockActions))
            {
                Match sm = OpenDoLineStripRegex.Match(raw);
                string cleaned = InboxQuizSpecParser.FlattenText(sm.Success ? sm.Groups["text"].Value : raw);
                if (string.IsNullOrEmpty(cleaned) || !seen.Add(InboxQuizSpecParser.ComputeShareKey(cleaned, idPrefixes))) continue;
                OwnerActClassification cls = InboxQuizSpecParser.ClassifyOwnerAct(cleaned);
                if (!cls.IsOwner) { hasAgentAct = true; continue; }
                if (string.IsNullOrEmpty(firstOwnerWhy)) firstOwnerWhy = cls.Why;
                ownerActs.Add(cleaned);
            }
            if (ownerActs.Count == 0) return;

            string latestDay = ownerActs.Select(InboxQuizSpecParser.ParseNotBeforeDate).Where(d => !string.IsNullOrEmpty(d)).OrderBy(d => d, StringComparer.Ordinal).LastOrDefault() ?? string.Empty;
            bool isNotYetDue = false;
            var dueActs = new List<string>();
            foreach (string act in ownerActs)
            {
                if (!string.IsNullOrEmpty(latestDay) && string.CompareOrdinal(latestDay, todayLocal) > 0 && !string.IsNullOrEmpty(InboxQuizSpecParser.ParseNotBeforeDate(act)))
                { isNotYetDue = true; continue; }
                dueActs.Add(act);
            }

            IReadOnlyList<string> effectiveActs = dueActs.Count > 0 ? dueActs : ownerActs;
            bool whole = !hasAgentAct && !isNotYetDue;
            string[] freedInclSelf = whole ? computeFreedInclSelf(new[] { t.Ref }) : Array.Empty<string>();
            string[] chain = whole ? computeDownstream(new[] { t.Ref }) : Array.Empty<string>();
            string fingerprint = InboxQuizSpecParser.ComputeShortHash(string.Join("\n", new[] { t.Status, t.StatusNote }.Concat(effectiveActs).Concat(freedInclSelf)));
            bool isDeferred = dueActs.Count > 0 && deferredFingerprints.TryGetValue(t.Ref, out string? savedFp) && string.Equals(savedFp, fingerprint, StringComparison.Ordinal);
            if (isDeferred) totalDeferred++;

            OwnerSittingKind sittingKind = InboxQuizSpecParser.ClassifySitting(string.Join("\n", effectiveActs));
            target.Add(new OwnerActionItem
            {
                Repo = t.RepoKey, TicketId = t.Id, TicketRef = t.Ref, Title = displayTitle, SpecPath = t.SpecPath, Status = t.Status, StatusNote = t.StatusNote,
                ActionTexts = effectiveActs, PrimaryActionText = effectiveActs[0], SittingKind = sittingKind, SittingKey = InboxQuizSpecParser.GetSittingKey(sittingKind),
                OwnerClassWhy = firstOwnerWhy, NotBeforeDate = latestDay, IsNotYetDue = dueActs.Count == 0 && isNotYetDue, IsDeferred = isDeferred,
                DeferFingerprint = fingerprint, UpdatedAtUtc = t.UpdatedAtUtc, AgeDays = ageDays, Priority = t.Priority, FreesCount = chain.Length, UnblockChain = chain,
            });
        }

        private static List<OwnerSittingGroup> BuildOwnerSittings(List<OwnerActionItem> items, InboxSortMode sortMode)
        {
            var groups = new List<OwnerSittingGroup>();
            foreach (OwnerSittingInfo info in InboxQuizSpecParser.GetAllSittings())
            {
                List<OwnerActionItem> members = items.Where(i => i.SittingKind == info.Kind).ToList();
                if (members.Count == 0) continue;
                List<OwnerActionItem> sorted = SortItems(members, sortMode, x => x.FreesCount, x => x.Priority, x => x.AgeDays, x => x.Repo, x => x.TicketRef).ToList();
                groups.Add(new OwnerSittingGroup
                {
                    SittingKind = info.Kind, SittingKey = info.Key, SittingTitle = info.Title, Items = sorted,
                    TotalFreesCount = sorted.SelectMany(m => m.UnblockChain).Distinct(StringComparer.OrdinalIgnoreCase).Count(),
                    DeferredCount = sorted.Count(m => m.IsDeferred), NotYetDueCount = sorted.Count(m => m.IsNotYetDue),
                    MaxPriority = sorted.Max(m => m.Priority), MaxAgeDays = sorted.Max(m => m.AgeDays),
                });
            }
            return sortMode switch
            {
                InboxSortMode.Oldest => groups.OrderByDescending(g => g.MaxAgeDays).ThenBy(g => g.SittingKey, StringComparer.Ordinal).ToList(),
                InboxSortMode.Project => groups.OrderBy(g => g.Items[0].Repo, StringComparer.OrdinalIgnoreCase).ThenBy(g => g.SittingKey, StringComparer.Ordinal).ToList(),
                _ => groups.OrderByDescending(g => g.TotalFreesCount).ThenByDescending(g => g.MaxPriority).ThenBy(g => g.SittingKey, StringComparer.Ordinal).ToList(),
            };
        }

        private static StalledTicketItem? DetectStalledTicket(TicketRecord t, RepoRecord repo, string displayTitle, double ageDays,
            Dictionary<string, QuarantineEntry> quarantineByKey, Dictionary<string, DateTime> releasedCutoffs, Dictionary<string, string> activeDropsByKey,
            HashSet<string> queueHeldTickets, Dictionary<string, Dictionary<string, IdleSeries>> idleMapByRepo, Func<IEnumerable<string>, string[]> computeDownstream)
        {
            StalledTicketKind? kind = null;
            string reason = string.Empty;

            QuarantineEntry? qe = FindQuarantineEntry(quarantineByKey, t);
            if (qe != null)
            {
                DateTime cutoff = FindReleasedCutoff(releasedCutoffs, t);
                bool released = cutoff > DateTime.MinValue && qe.NewestLocal > DateTime.MinValue && cutoff >= qe.NewestLocal;
                if (!released && !IsSpecOwnerEdited(t.SpecPath, qe.NewestLocal, qe.SpecHash))
                { kind = StalledTicketKind.Quarantined; reason = string.IsNullOrWhiteSpace(qe.Reason) ? "quarantined" : $"quarantined: {qe.Reason}"; }
            }
            if (kind == null && activeDropsByKey.TryGetValue(t.Ref, out string? dropStatus))
            { kind = StalledTicketKind.Dropped; reason = string.IsNullOrWhiteSpace(dropStatus) ? "dropped by dispatcher" : $"dropped at {dropStatus}"; }
            if (kind == null)
            {
                if (!idleMapByRepo.TryGetValue(repo.Key, out Dictionary<string, IdleSeries>? idleMap)) idleMapByRepo[repo.Key] = idleMap = ReadRepoIdleSeries(repo);
                if (idleMap.TryGetValue(t.Id, out IdleSeries? series) && series.Count >= repo.IdleThreshold && !IsSpecOwnerEdited(t.SpecPath, series.LastFinishedLocal, series.LastSpecHash))
                { kind = StalledTicketKind.IdleHold; reason = string.IsNullOrWhiteSpace(series.LastOutcome) ? $"idle hold ({series.Count} runs)" : $"idle hold ({series.Count} runs, last: {series.LastOutcome})"; }
            }
            if (kind == null && queueHeldTickets.Contains(t.Ref))
            { kind = StalledTicketKind.QueueHold; reason = "held in PORTFOLIO_QUEUE.md"; }
            if (kind == null) return null;

            string[] chain = computeDownstream(new[] { t.Ref });
            return new StalledTicketItem
            {
                Repo = t.RepoKey, TicketId = t.Id, TicketRef = t.Ref, Title = displayTitle, SpecPath = t.SpecPath, Status = t.Status,
                StallKind = kind.Value, Reason = reason, UpdatedAtUtc = t.UpdatedAtUtc, AgeDays = ageDays, Priority = t.Priority, FreesCount = chain.Length, UnblockChain = chain,
            };
        }

        private static bool MatchesFilter(InboxFilterCriteria f, string repo, double ageDays, int priority, string ticketRef, string title, string body, string extra)
        {
            if (!string.IsNullOrWhiteSpace(f.ProjectKey) && !string.Equals(repo, f.ProjectKey.Trim(), StringComparison.OrdinalIgnoreCase)) return false;
            if (!MatchesAge(f, ageDays)) return false;
            if (f.MinPriority.HasValue && priority < f.MinPriority.Value) return false;
            if (!string.IsNullOrWhiteSpace(f.SearchText))
            {
                string q = f.SearchText.Trim();
                if (!ticketRef.Contains(q, StringComparison.OrdinalIgnoreCase) && !title.Contains(q, StringComparison.OrdinalIgnoreCase) &&
                    !body.Contains(q, StringComparison.OrdinalIgnoreCase) && !extra.Contains(q, StringComparison.OrdinalIgnoreCase) && !repo.Contains(q, StringComparison.OrdinalIgnoreCase))
                    return false;
            }
            return true;
        }

        private static bool MatchesAge(InboxFilterCriteria f, double ageDays)
        {
            if (f.AgeBucket == InboxAgeBucket.UnderOneDay && ageDays >= 1.0) return false;
            if (f.AgeBucket == InboxAgeBucket.OneToSevenDays && (ageDays < 1.0 || ageDays > 7.0)) return false;
            if (f.AgeBucket == InboxAgeBucket.OverSevenDays && ageDays <= 7.0) return false;
            if (f.AgeBucket == InboxAgeBucket.OverThirtyDays && ageDays <= 30.0) return false;
            if (f.MinAgeDays.HasValue && ageDays < f.MinAgeDays.Value) return false;
            if (f.MaxAgeDays.HasValue && ageDays > f.MaxAgeDays.Value) return false;
            return true;
        }

        private static IEnumerable<T> SortItems<T>(IEnumerable<T> src, InboxSortMode mode, Func<T, int> frees, Func<T, int> prio, Func<T, double> age, Func<T, string> repo, Func<T, string> key) => mode switch
        {
            InboxSortMode.Oldest => src.OrderByDescending(age).ThenByDescending(frees).ThenBy(key, StringComparer.OrdinalIgnoreCase),
            InboxSortMode.Project => src.OrderBy(repo, StringComparer.OrdinalIgnoreCase).ThenByDescending(prio).ThenBy(key, StringComparer.OrdinalIgnoreCase),
            _ => src.OrderByDescending(frees).ThenByDescending(prio).ThenByDescending(age).ThenBy(key, StringComparer.OrdinalIgnoreCase),
        };

        private static IEnumerable<SharedQuizQuestionGroup> SortQuestions(IEnumerable<SharedQuizQuestionGroup> src, InboxSortMode mode) => mode switch
        {
            InboxSortMode.Oldest => src.OrderByDescending(x => x.MaxAgeDays).ThenByDescending(x => x.TotalFreesCount).ThenBy(x => x.ShareKey, StringComparer.Ordinal),
            InboxSortMode.Project => src.OrderBy(x => x.AffectedTickets.Count > 0 ? x.AffectedTickets[0] : string.Empty, StringComparer.OrdinalIgnoreCase).ThenByDescending(x => x.MaxPriority).ThenBy(x => x.ShareKey, StringComparer.Ordinal),
            _ => src.OrderByDescending(x => x.TotalFreesCount).ThenByDescending(x => x.MaxPriority).ThenByDescending(x => x.MaxAgeDays).ThenBy(x => x.ShareKey, StringComparer.Ordinal),
        };

        private static string ResolveAlias(Dictionary<string, Dictionary<string, string>> aliasesByRepo, string repoKey, string id)
            => aliasesByRepo.TryGetValue(repoKey, out Dictionary<string, string>? map) && map.TryGetValue(id, out string? canonical) ? canonical : id;

        private static QuarantineEntry? FindQuarantineEntry(Dictionary<string, QuarantineEntry> map, TicketRecord t)
        {
            if (map.TryGetValue(t.Ref, out QuarantineEntry? direct)) return direct;
            for (int i = 0; i < t.FormerIds.Count; i++) if (map.TryGetValue($"{t.RepoKey}:{t.FormerIds[i]}", out QuarantineEntry? old)) return old;
            return null;
        }

        private static DateTime FindReleasedCutoff(Dictionary<string, DateTime> cutoffs, TicketRecord t)
        {
            DateTime best = cutoffs.TryGetValue(t.Ref, out DateTime cur) ? cur : DateTime.MinValue;
            for (int i = 0; i < t.FormerIds.Count; i++) if (cutoffs.TryGetValue($"{t.RepoKey}:{t.FormerIds[i]}", out DateTime old) && old > best) best = old;
            return best;
        }

        private static bool IsSpecOwnerEdited(string specPath, DateTime finishedLocal, string storedHash)
        {
            if (string.IsNullOrWhiteSpace(specPath) || finishedLocal == DateTime.MinValue) return false;
            try
            {
                if (!File.Exists(specPath) || File.GetLastWriteTimeUtc(specPath).ToLocalTime() <= finishedLocal.AddSeconds(IdleLiftGraceSeconds)) return false;
                if (!string.IsNullOrWhiteSpace(storedHash))
                {
                    string curHash = ComputeSpecOwnerHash(specPath);
                    if (!string.IsNullOrEmpty(curHash) && string.Equals(curHash, storedHash, StringComparison.Ordinal)) return false;
                }
                return true;
            }
            catch { return false; }
        }

        private static string ComputeSpecOwnerHash(string specPath)
        {
            string raw = ReadSharedTextOrEmpty(specPath);
            if (string.IsNullOrEmpty(raw)) return string.Empty;
            string[] kept = raw.Replace("\r\n", "\n", StringComparison.Ordinal).Replace("\r", "\n", StringComparison.Ordinal).Split('\n')
                .Where(l => !OwnerHashSkipLineRegex.IsMatch(l)).ToArray();
            return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(string.Join("\n", kept)))).ToLowerInvariant();
        }

        private static Dictionary<string, IdleSeries> ReadRepoIdleSeries(RepoRecord repo)
        {
            var map = new Dictionary<string, IdleSeries>(StringComparer.OrdinalIgnoreCase);
            string runsDir = Path.Combine(repo.Path, "temp", "spec-queue");
            if (!Directory.Exists(runsDir)) return map;

            string[] files;
            try { files = PqFileEngineBridge.ListFiles(runsDir, "runs-*.jsonl"); } catch { return map; }

            var byId = new Dictionary<string, List<IdleRunRow>>(StringComparer.OrdinalIgnoreCase);
            foreach (string file in files)
            {
                foreach (string rawLine in ReadSharedLinesOrEmpty(file))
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
                        if (!byId.TryGetValue(id, out List<IdleRunRow>? list)) byId[id] = list = new List<IdleRunRow>();
                        list.Add(new IdleRunRow
                        {
                            FinishedLocal = ParseRowLocalTime(GetStringProp(el, "finishedAt")), Outcome = GetStringProp(el, "outcome"),
                            Moved = GetBoolProp(el, "moved"), Progressed = GetBoolProp(el, "progressed"),
                            StatusBefore = GetStringProp(el, "statusBefore"), StatusAfter = GetStringProp(el, "statusAfter"), SpecHash = GetStringProp(el, "specHash"),
                        });
                    }
                    catch { }
                }
            }

            foreach (KeyValuePair<string, List<IdleRunRow>> kv in byId)
            {
                List<IdleRunRow> ordered = kv.Value.OrderBy(r => r.FinishedLocal).ToList();
                int count = 0; string lastOutcome = string.Empty, lastSpecHash = string.Empty; DateTime lastFinished = DateTime.MinValue;
                for (int i = ordered.Count - 1; i >= 0; i--)
                {
                    IdleRunRow rec = ordered[i];
                    bool repeatPark = false;
                    if (rec.Moved || rec.Progressed)
                    {
                        if (RepeatParkStatuses.Contains(rec.StatusAfter))
                            for (int j = i - 1; j >= Math.Max(0, i - 3); j--)
                                if (ordered[j].StatusBefore == rec.StatusAfter || ordered[j].StatusAfter == rec.StatusAfter) { repeatPark = true; break; }
                        if (!repeatPark) break;
                    }
                    if (!repeatPark && IdleNeutralOutcomes.Contains(rec.Outcome)) continue;
                    if (!repeatPark && !repo.IdleOutcomes.Contains(rec.Outcome)) break;
                    if (count == 0) { lastOutcome = rec.Outcome; lastFinished = rec.FinishedLocal; lastSpecHash = rec.SpecHash; }
                    count++;
                }
                map[kv.Key] = new IdleSeries { Count = count, LastOutcome = lastOutcome, LastFinishedLocal = lastFinished, LastSpecHash = lastSpecHash };
            }
            return map;
        }

        private static List<RepoRecord> ReadRegistryRepos(string portfolioRoot)
        {
            var result = new List<RepoRecord>();
            string path = Path.Combine(portfolioRoot, "repos.json");
            if (!File.Exists(path)) path = Path.Combine(portfolioRoot, "registry.json");
            string json = ReadSharedTextOrEmpty(path);
            if (string.IsNullOrWhiteSpace(json)) return result;
            try
            {
                using JsonDocument doc = JsonDocument.Parse(json);
                if (!doc.RootElement.TryGetProperty("repos", out JsonElement reposEl) || reposEl.ValueKind != JsonValueKind.Array) return result;
                foreach (JsonElement el in reposEl.EnumerateArray())
                {
                    if (el.ValueKind != JsonValueKind.Object) continue;
                    string key = GetStringProp(el, "key");
                    if (!string.IsNullOrWhiteSpace(key)) result.Add(new RepoRecord { Key = key, Path = GetStringProp(el, "path") });
                }
            }
            catch { }
            return result;
        }

        private static Dictionary<string, string> ReadDeferredOwnerActions(string portfolioRoot)
        {
            var map = new Dictionary<string, string>(StringComparer.Ordinal);
            string json = ReadSharedTextOrEmpty(Path.Combine(portfolioRoot, "owner-acts-later.json"));
            if (string.IsNullOrWhiteSpace(json)) return map;
            try
            {
                using JsonDocument doc = JsonDocument.Parse(json);
                if (doc.RootElement.ValueKind != JsonValueKind.Object) return map;
                foreach (JsonProperty prop in doc.RootElement.EnumerateObject())
                    if (prop.Value.ValueKind == JsonValueKind.String) map[prop.Name] = prop.Value.GetString() ?? string.Empty;
            }
            catch { }
            return map;
        }

        private static Dictionary<string, QuarantineEntry> ReadQuarantineEntries(string portfolioRoot, out Dictionary<string, DateTime> releasedCutoffs)
        {
            var entries = new Dictionary<string, QuarantineEntry>(StringComparer.Ordinal);
            releasedCutoffs = new Dictionary<string, DateTime>(StringComparer.Ordinal);
            string path = Path.Combine(portfolioRoot, "run", "quarantine.json");
            if (!File.Exists(path)) path = Path.Combine(portfolioRoot, "quarantine.json");
            string json = ReadSharedTextOrEmpty(path);
            if (string.IsNullOrWhiteSpace(json)) return entries;
            try
            {
                using JsonDocument doc = JsonDocument.Parse(json);
                if (doc.RootElement.ValueKind != JsonValueKind.Object) return entries;
                if (doc.RootElement.TryGetProperty("entries", out JsonElement entriesEl) && entriesEl.ValueKind == JsonValueKind.Object)
                    foreach (JsonProperty prop in entriesEl.EnumerateObject())
                        if (prop.Value.ValueKind == JsonValueKind.Object)
                            entries[prop.Name] = new QuarantineEntry { Reason = GetStringProp(prop.Value, "reason"), NewestLocal = ParseRowLocalTime(GetStringProp(prop.Value, "newest")), SpecHash = GetStringProp(prop.Value, "specHash") };
                if (doc.RootElement.TryGetProperty("released", out JsonElement relEl) && relEl.ValueKind == JsonValueKind.Object)
                    foreach (JsonProperty prop in relEl.EnumerateObject())
                        if (prop.Value.ValueKind == JsonValueKind.String) { DateTime dt = ParseRowLocalTime(prop.Value.GetString() ?? string.Empty); if (dt > DateTime.MinValue) releasedCutoffs[prop.Name] = dt; }
            }
            catch { }
            return entries;
        }

        private static Dictionary<string, string> ReadActiveDrops(string portfolioRoot)
        {
            var result = new Dictionary<string, string>(StringComparer.Ordinal);
            string logDir = Path.Combine(portfolioRoot, "log");
            if (!Directory.Exists(logDir)) return result;
            string[] files;
            try { files = PqFileEngineBridge.ListFiles(logDir, "events-*.jsonl"); Array.Sort(files, StringComparer.Ordinal); } catch { return result; }

            var decided = new HashSet<string>(StringComparer.Ordinal);
            for (int fi = files.Length - 1; fi >= 0; fi--)
            {
                string[] lines = ReadSharedLinesOrEmpty(files[fi]);
                for (int i = lines.Length - 1; i >= 0; i--)
                {
                    if (lines[i].IndexOf("\"ev\":\"ticket.drop", StringComparison.Ordinal) < 0) continue;
                    try
                    {
                        using JsonDocument doc = JsonDocument.Parse(lines[i]);
                        JsonElement el = doc.RootElement;
                        string ev = GetStringProp(el, "ev");
                        if (ev != "ticket.dropped" && ev != "ticket.dropLifted") continue;
                        string repo = GetStringProp(el, "repo"), id = GetStringProp(el, "id");
                        if (string.IsNullOrEmpty(repo) || string.IsNullOrEmpty(id) || !decided.Add($"{repo}:{id}")) continue;
                        if (ev == "ticket.dropped") result[$"{repo}:{id}"] = el.TryGetProperty("d", out JsonElement dEl) && dEl.ValueKind == JsonValueKind.Object ? GetStringProp(dEl, "statusAt") : string.Empty;
                    }
                    catch { }
                }
            }
            return result;
        }

        private static HashSet<string> ReadQueueHeldTickets(string portfolioRoot)
        {
            var held = new HashSet<string>(StringComparer.Ordinal);
            bool inHold = false;
            foreach (string raw in ReadSharedLinesOrEmpty(Path.Combine(portfolioRoot, "PORTFOLIO_QUEUE.md")))
            {
                string trimmed = raw.Trim();
                if (trimmed.Length == 0) continue;
                if (string.Equals(trimmed, "hold", StringComparison.OrdinalIgnoreCase)) { inHold = true; continue; }
                if (trimmed.StartsWith("#", StringComparison.Ordinal) || QueueHeaderRegex.IsMatch(trimmed)) continue;
                if (long.TryParse(trimmed, NumberStyles.Integer, CultureInfo.InvariantCulture, out _) || trimmed == "--") { inHold = false; continue; }
                if (!inHold) continue;
                int hashIdx = trimmed.IndexOf('#');
                string token = (hashIdx >= 0 ? trimmed.Substring(0, hashIdx) : trimmed).Trim().Split(new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? string.Empty;
                Match rm = QueueRowRegex.Match(token);
                if (rm.Success && rm.Groups["id"].Success && rm.Groups["id"].Value != "*") held.Add($"{rm.Groups["repo"].Value}:{rm.Groups["id"].Value}");
            }
            return held;
        }

        private static void ReadRepoProfile(RepoRecord repo)
        {
            string json = ReadSharedTextOrEmpty(Path.Combine(repo.Path, ".sza-profile.json"));
            if (string.IsNullOrWhiteSpace(json)) return;
            try
            {
                using JsonDocument doc = JsonDocument.Parse(json);
                JsonElement root = doc.RootElement;
                if (root.TryGetProperty("paths", out JsonElement pathsEl) && pathsEl.ValueKind == JsonValueKind.Object)
                {
                    string journal = GetStringProp(pathsEl, "journal");
                    if (!string.IsNullOrWhiteSpace(journal)) repo.JournalPath = journal;
                }
                var patterns = new List<string>();
                if (root.TryGetProperty("grammar", out JsonElement gramEl) && gramEl.ValueKind == JsonValueKind.Object)
                {
                    string tid = GetStringProp(gramEl, "ticketIdPattern");
                    if (!string.IsNullOrWhiteSpace(tid)) patterns.Add(StripAnchors(tid));
                    if (gramEl.TryGetProperty("legacyTicketIdPatterns", out JsonElement legEl) && legEl.ValueKind == JsonValueKind.Array)
                        foreach (JsonElement item in legEl.EnumerateArray())
                            if (item.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(item.GetString())) patterns.Add(StripAnchors(item.GetString()!));
                }
                if (patterns.Count > 0)
                {
                    string combined = patterns.Count == 1 ? "^" + patterns[0] + "$" : "^(?:" + string.Join("|", patterns.Distinct(StringComparer.Ordinal).Select(p => "(?:" + p + ")")) + ")$";
                    try { repo.TicketIdRegex = new Regex(combined, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant); } catch { }
                }
                if (root.TryGetProperty("runner", out JsonElement runEl) && runEl.ValueKind == JsonValueKind.Object)
                {
                    if (runEl.TryGetProperty("idleRunThreshold", out JsonElement thrEl) && thrEl.TryGetInt32(out int thr) && thr >= 1) repo.IdleThreshold = thr;
                    if (runEl.TryGetProperty("idleOutcomes", out JsonElement ocEl) && ocEl.ValueKind == JsonValueKind.Array)
                    {
                        var outcomes = new HashSet<string>(ocEl.EnumerateArray().Where(i => i.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(i.GetString())).Select(i => i.GetString()!), StringComparer.Ordinal);
                        if (outcomes.Count > 0)
                        {
                            if (outcomes.Contains("no-progress") || outcomes.Contains("no-progress-or-claim-lost")) { outcomes.Add("no-progress"); outcomes.Add("no-progress-or-claim-lost"); }
                            if (outcomes.Contains("timeout")) outcomes.Add("ceiling-hit");
                            repo.IdleOutcomes = outcomes;
                        }
                    }
                }
            }
            catch { }
        }

        private static void ReadRepoCanon(RepoRecord repo)
        {
            string json = ReadSharedTextOrEmpty(Path.Combine(repo.Path, ".sza-canon.json"));
            if (string.IsNullOrWhiteSpace(json)) return;
            try
            {
                using JsonDocument doc = JsonDocument.Parse(json);
                JsonElement root = doc.RootElement;
                if (root.TryGetProperty("overlay", out JsonElement ovEl) && ovEl.ValueKind == JsonValueKind.Array)
                    repo.CanonOverlays = ovEl.EnumerateArray().Where(i => i.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(i.GetString())).Select(i => i.GetString()!).ToArray();
                if (root.TryGetProperty("channels", out JsonElement chEl) && chEl.ValueKind == JsonValueKind.Array)
                {
                    var channels = new List<ExternalChannelConfig>();
                    foreach (JsonElement item in chEl.EnumerateArray())
                    {
                        if (item.ValueKind != JsonValueKind.Object) continue;
                        string id = GetStringProp(item, "id"), storeId = GetStringProp(item, "storeId"), track = GetStringProp(item, "track");
                        if (item.TryGetProperty("spec", out JsonElement specEl) && specEl.ValueKind == JsonValueKind.Object)
                        {
                            if (string.IsNullOrEmpty(id)) id = GetStringProp(specEl, "id");
                            if (string.IsNullOrEmpty(storeId)) storeId = GetStringProp(specEl, "storeId");
                            if (string.IsNullOrEmpty(track)) track = GetStringProp(specEl, "track");
                        }
                        channels.Add(new ExternalChannelConfig { Kind = GetStringProp(item, "kind"), Id = id, StoreId = storeId, Track = track });
                    }
                    repo.Channels = channels;
                }
            }
            catch { }
        }

        private static string ReadBuildHintPath(string repoPath)
        {
            string json = ReadSharedTextOrEmpty(Path.Combine(repoPath, "docs", "release-ledger.json"));
            if (string.IsNullOrWhiteSpace(json)) return string.Empty;
            try
            {
                using JsonDocument doc = JsonDocument.Parse(json);
                if (!doc.RootElement.TryGetProperty("builds", out JsonElement buildsEl) || buildsEl.ValueKind != JsonValueKind.Array) return string.Empty;
                string newest = string.Empty;
                foreach (JsonElement b in buildsEl.EnumerateArray())
                {
                    if (b.ValueKind != JsonValueKind.Object) continue;
                    string path = GetStringProp(b, "path");
                    if (string.IsNullOrWhiteSpace(path)) path = GetStringProp(b, "artifact");
                    if (!string.IsNullOrWhiteSpace(path)) newest = path;
                }
                return newest;
            }
            catch { return string.Empty; }
        }

        private static List<TicketRecord> ReadLedgerRows(RepoRecord repo, string ledgerPath)
        {
            var rows = new List<TicketRecord>();
            foreach (string rawLine in ReadSharedLinesOrEmpty(ledgerPath))
            {
                string line = rawLine.Trim().TrimStart('\uFEFF');
                if (line.Length == 0) continue;
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(line);
                    JsonElement el = doc.RootElement;
                    if (el.ValueKind != JsonValueKind.Object) continue;
                    string id = GetStringProp(el, "id");
                    if (string.IsNullOrWhiteSpace(id)) continue;
                    string fileRel = GetStringProp(el, "file"), updatedRaw = GetStringProp(el, "updated");
                    string[] formerIds = el.TryGetProperty("formerIds", out JsonElement fEl) && fEl.ValueKind == JsonValueKind.Array
                        ? fEl.EnumerateArray().Where(i => i.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(i.GetString())).Select(i => i.GetString()!).ToArray()
                        : Array.Empty<string>();
                    int priority = el.TryGetProperty("priority", out JsonElement pEl) && pEl.TryGetInt32(out int pVal) ? pVal : 0;
                    rows.Add(new TicketRecord
                    {
                        RepoKey = repo.Key, Id = id, Ref = $"{repo.Key}:{id}", Name = GetStringProp(el, "name"), Title = GetStringProp(el, "title"),
                        Status = GetStringProp(el, "status"), StatusNote = Regex.Replace(GetStringProp(el, "statusNote"), @"\s*[\r\n]+\s*", " ").Trim(),
                        Priority = priority, UpdatedRaw = updatedRaw, UpdatedAtUtc = ParseUpdatedUtc(updatedRaw),
                        SpecPath = string.IsNullOrWhiteSpace(fileRel) ? string.Empty : ResolveRepoRelativePath(repo.Path, fileRel), FormerIds = formerIds,
                    });
                }
                catch { }
            }
            return rows;
        }

        private static DateTimeOffset? ParseUpdatedUtc(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return null;
            if (DateTimeOffset.TryParse(raw, CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out DateTimeOffset dto)) return dto.ToUniversalTime();
            if (DateTime.TryParseExact(raw, new[] { "yyyy-MM-dd HH:mm", "yyyy-MM-dd", "yy-MM-dd HH:mm" }, CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out DateTime dt)) return new DateTimeOffset(dt).ToUniversalTime();
            return null;
        }

        private static DateTime ParseRowLocalTime(string raw) => !string.IsNullOrWhiteSpace(raw) && DateTime.TryParse(raw, CultureInfo.InvariantCulture, DateTimeStyles.None, out DateTime dt) ? dt : DateTime.MinValue;
        private static string StripAnchors(string pattern) => pattern.Trim().TrimStart('^').TrimEnd('$');
        private static string ResolveRepoRelativePath(string repoPath, string relOrAbs) { string n = relOrAbs.Replace('/', Path.DirectorySeparatorChar); return Path.IsPathRooted(n) ? Path.GetFullPath(n) : Path.GetFullPath(Path.Combine(repoPath, n)); }
        private static string GetStringProp(JsonElement obj, string name) => obj.TryGetProperty(name, out JsonElement val) && val.ValueKind == JsonValueKind.String ? (val.GetString() ?? string.Empty) : string.Empty;
        private static bool GetBoolProp(JsonElement obj, string name) => obj.TryGetProperty(name, out JsonElement val) && val.ValueKind == JsonValueKind.True;

        public static string ReadSharedTextOrEmpty(string path)
        {
            try
            {
                if (string.IsNullOrWhiteSpace(path) || !File.Exists(path)) return string.Empty;
                using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                using var sr = new StreamReader(fs, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
                return sr.ReadToEnd();
            }
            catch { return string.Empty; }
        }

        private static string[] ReadSharedLinesOrEmpty(string path)
        {
            string text = ReadSharedTextOrEmpty(path);
            return string.IsNullOrEmpty(text) ? Array.Empty<string>() : text.TrimStart('\uFEFF').Replace("\r\n", "\n", StringComparison.Ordinal).Replace("\r", "\n", StringComparison.Ordinal).Split('\n');
        }

        private sealed class RepoRecord
        {
            public string Key { get; init; } = string.Empty;
            public string Path { get; init; } = string.Empty;
            public string JournalPath { get; set; } = DefaultJournalPath;
            public Regex TicketIdRegex { get; set; } = new Regex(DefaultTicketIdPattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
            public IReadOnlyList<string> CanonOverlays { get; set; } = Array.Empty<string>();
            public IReadOnlyList<ExternalChannelConfig> Channels { get; set; } = Array.Empty<ExternalChannelConfig>();
            public string BuildHintPath { get; set; } = string.Empty;
            public int IdleThreshold { get; set; } = DefaultIdleThreshold;
            public HashSet<string> IdleOutcomes { get; set; } = new HashSet<string>(DefaultIdleOutcomes, StringComparer.Ordinal);
        }

        private sealed class TicketRecord
        {
            public string RepoKey { get; init; } = string.Empty;
            public string Id { get; init; } = string.Empty;
            public string Ref { get; init; } = string.Empty;
            public string Name { get; init; } = string.Empty;
            public string Title { get; init; } = string.Empty;
            public string Status { get; init; } = string.Empty;
            public string StatusNote { get; init; } = string.Empty;
            public int Priority { get; init; }
            public string UpdatedRaw { get; init; } = string.Empty;
            public DateTimeOffset? UpdatedAtUtc { get; init; }
            public string SpecPath { get; init; } = string.Empty;
            public IReadOnlyList<string> FormerIds { get; init; } = Array.Empty<string>();
        }

        private sealed class QuestionGroupBuilder
        {
            public string ShareKey { get; }
            public string QuestionText { get; }
            public List<QuizQuestionItem> Items { get; } = new List<QuizQuestionItem>();
            public IReadOnlyList<QuizQuestionOption> BestOptions { get; private set; } = Array.Empty<QuizQuestionOption>();
            public QuestionGroupBuilder(string shareKey, string questionText) { ShareKey = shareKey; QuestionText = questionText; }
            public void Add(QuizQuestionItem item) { Items.Add(item); if (BestOptions.Count == 0 && item.Options.Count > 0) BestOptions = item.Options; }
        }

        private sealed class QuarantineEntry { public string Reason { get; init; } = string.Empty; public DateTime NewestLocal { get; init; } = DateTime.MinValue; public string SpecHash { get; init; } = string.Empty; }
        private sealed class IdleRunRow { public DateTime FinishedLocal { get; init; } public string Outcome { get; init; } = string.Empty; public bool Moved { get; init; } public bool Progressed { get; init; } public string StatusBefore { get; init; } = string.Empty; public string StatusAfter { get; init; } = string.Empty; public string SpecHash { get; init; } = string.Empty; }
        private sealed class IdleSeries { public int Count { get; init; } public string LastOutcome { get; init; } = string.Empty; public DateTime LastFinishedLocal { get; init; } = DateTime.MinValue; public string LastSpecHash { get; init; } = string.Empty; }
    }
}
