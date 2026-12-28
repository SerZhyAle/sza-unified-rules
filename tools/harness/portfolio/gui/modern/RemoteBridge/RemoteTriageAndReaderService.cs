#nullable enable
// CANONR-1059 (child 1/6 of CANONR-0945): Remote Bridge triage, reader, attachment, report,
// and decision service wired to InboxQuizScanner (CANONR-1031), InboxQuizDecisionService (CANONR-1032),
// TicketAttachmentService, TicketTimelineService, DailyWatchFeedReader, and NightlyStateReader.
// Pure .NET: zero WPF, zero sockets, zero listeners, zero process starts, zero direct ledger edits,
// zero batch approval APIs.
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using PQShell.Modern.Data;
using PQShell.Modern.Health;
using PQShell.Modern.InboxQuiz;
using PQShell.Modern.Workbench;

namespace PQShell.Modern.RemoteBridge
{
    public sealed class RemoteTriageAndReaderService
    {
        public const int MaxSpecReaderContentBytes = 44 * 1024;
        public const int MaxAttachmentChunkRawBytes = 36 * 1024;
        public const int MaxAttachmentFileBytes = 4 * 1024 * 1024;
        public const int MaxScreenshotDecodedBytes = 45 * 1024;
        public const int DefaultMaxTimelinePasses = 30;
        public const int MaxTimelinePasses = 100;

        private const int SafePayloadBudgetBytes = RemoteWireFraming.MaxCommandPayloadBytes - 2048;

        private static readonly byte[] PngSignature = { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
        private static readonly byte[] JpegSignature = { 0xFF, 0xD8, 0xFF };
        private static readonly byte[] RiffSignature = { 0x52, 0x49, 0x46, 0x46 };
        private static readonly byte[] WebpSignature = { 0x57, 0x45, 0x42, 0x50 };

        private static readonly HashSet<char> InvalidFileNameChars = new HashSet<char>(Path.GetInvalidFileNameChars());

        private readonly string portfolioRoot;
        private readonly InboxQuizScanner scanner;
        private readonly InboxQuizDecisionService? decisionService;
        private readonly IPortfolioDataService? dataService;
        private readonly DailyWatchFeedReader dailyWatchReader;
        private readonly NightlyStateReader nightlyReader;
        private readonly Func<DateTimeOffset> clock;

        public RemoteTriageAndReaderService(
            string portfolioRoot,
            InboxQuizScanner? scanner = null,
            InboxQuizDecisionService? decisionService = null,
            IPortfolioDataService? dataService = null,
            DailyWatchFeedReader? dailyWatchReader = null,
            NightlyStateReader? nightlyReader = null,
            Func<DateTimeOffset>? clock = null)
        {
            this.portfolioRoot = portfolioRoot ?? string.Empty;
            this.clock = clock ?? (() => DateTimeOffset.UtcNow);
            this.scanner = scanner ?? new InboxQuizScanner(this.clock);
            this.decisionService = decisionService;
            this.dataService = dataService;
            this.dailyWatchReader = dailyWatchReader ?? new DailyWatchFeedReader();
            this.nightlyReader = nightlyReader ?? new NightlyStateReader();
        }

        public event EventHandler? MutationApplied;

        public static RemoteTriageAndReaderService CreateDefault(
            string portfolioRoot, IPortfolioDataService? dataService = null, string? harnessRoot = null,
            InboxQuizScanner? scanner = null, InboxQuizDecisionService? decisionService = null, Func<DateTimeOffset>? clock = null)
        {
            string resolvedPortfolio = portfolioRoot ?? string.Empty;
            InboxQuizDecisionService? effectiveDecision = decisionService;
            if (effectiveDecision == null)
            {
                string resolvedHarness = ResolveDefaultHarnessRoot(harnessRoot);
                if (resolvedHarness.Length > 0)
                    effectiveDecision = new InboxQuizDecisionService(resolvedHarness, resolvedPortfolio, portfolioDataService: dataService, clock: clock);
            }
            return new RemoteTriageAndReaderService(resolvedPortfolio, scanner: scanner, decisionService: effectiveDecision, dataService: dataService, clock: clock);
        }

        public static string ResolveDefaultHarnessRoot(string? explicitRoot = null)
        {
            if (!string.IsNullOrWhiteSpace(explicitRoot) && Directory.Exists(explicitRoot)) return Path.GetFullPath(explicitRoot);
            string? envRoot = Environment.GetEnvironmentVariable("SZA_HARNESS_ROOT");
            if (!string.IsNullOrWhiteSpace(envRoot) && Directory.Exists(envRoot)) return Path.GetFullPath(envRoot);
            try
            {
                string? dir = AppContext.BaseDirectory;
                for (int i = 0; i < 10 && !string.IsNullOrWhiteSpace(dir); i++)
                {
                    if (File.Exists(Path.Combine(dir, "spec_catalog", "update.ps1"))) return Path.GetFullPath(dir);
                    if (File.Exists(Path.Combine(dir, "tools", "harness", "spec_catalog", "update.ps1"))) return Path.GetFullPath(Path.Combine(dir, "tools", "harness"));
                    dir = Path.GetDirectoryName(dir);
                }
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
            return PQShell.Modern.Data.PqCheckout.HarnessRoot() ?? string.Empty;
        }

        private void NotifyMutationApplied()
        {
            try { MutationApplied?.Invoke(this, EventArgs.Empty); }
            catch { } // Listener failures must never disrupt the remote command response.
        }

        public static bool IsBatchApprovalTarget(string? rawTarget)
        {
            string trimmed = (rawTarget ?? string.Empty).Trim();
            if (trimmed.Length == 0) return false;
            if (string.Equals(trimmed, "all", StringComparison.OrdinalIgnoreCase)) return true;
            if (string.Equals(trimmed, "*", StringComparison.Ordinal)) return true;
            if (trimmed.IndexOf(',') >= 0 || trimmed.IndexOf(';') >= 0) return true;
            return false;
        }

        public static bool ValidateSafeFileName(string? name, out string cleanName, out string reason)
        {
            cleanName = string.Empty;
            reason = "path-traversal-refused";
            if (string.IsNullOrWhiteSpace(name)) return false;

            string raw = name.Trim();
            if (raw.IndexOf('\0') >= 0) return false;
            if (raw.IndexOf('/') >= 0 || raw.IndexOf('\\') >= 0 || raw.IndexOf(':') >= 0) return false;
            if (raw.Contains("..", StringComparison.Ordinal)) return false;
            if (string.Equals(raw, ".", StringComparison.Ordinal)) return false;
            if (Path.IsPathRooted(raw)) return false;

            foreach (char c in raw)
            {
                if (c < 0x20 || InvalidFileNameChars.Contains(c)) return false;
            }

            string fileNameOnly = Path.GetFileName(raw);
            if (!string.Equals(fileNameOnly, raw, StringComparison.Ordinal) || fileNameOnly.Length == 0) return false;

            cleanName = fileNameOnly;
            reason = string.Empty;
            return true;
        }

        public static bool IsSafeAttachmentPath(string attachmentsDir, string candidatePath)
        {
            if (string.IsNullOrWhiteSpace(attachmentsDir) || string.IsNullOrWhiteSpace(candidatePath)) return false;
            try
            {
                string rootFull = Path.GetFullPath(attachmentsDir).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)
                    + Path.DirectorySeparatorChar;
                string candFull = Path.GetFullPath(candidatePath);
                if (!candFull.StartsWith(rootFull, StringComparison.OrdinalIgnoreCase)) return false;

                string rel = candFull.Substring(rootFull.Length);
                if (rel.Length == 0 || rel.IndexOf(Path.DirectorySeparatorChar) >= 0 || rel.IndexOf(Path.AltDirectorySeparatorChar) >= 0)
                {
                    return false;
                }

                if (Directory.Exists(attachmentsDir))
                {
                    FileAttributes dirAttrs = File.GetAttributes(attachmentsDir);
                    if ((dirAttrs & FileAttributes.ReparsePoint) != 0) return false;
                }

                if (File.Exists(candFull))
                {
                    FileAttributes fileAttrs = File.GetAttributes(candFull);
                    if ((fileAttrs & FileAttributes.ReparsePoint) != 0) return false;
                }

                return true;
            }
            catch (Exception ex) when (ex is ArgumentException || ex is NotSupportedException || ex is PathTooLongException || ex is IOException || ex is UnauthorizedAccessException)
            {
                return false;
            }
        }

        public static string MimeTypeOf(string? pathOrName)
        {
            string ext = Path.GetExtension(pathOrName ?? string.Empty).ToLowerInvariant();
            return ext switch
            {
                ".png" => "image/png",
                ".jpg" or ".jpeg" => "image/jpeg",
                ".gif" => "image/gif",
                ".bmp" => "image/bmp",
                ".webp" => "image/webp",
                ".tif" or ".tiff" => "image/tiff",
                ".ico" => "image/x-icon",
                ".wav" => "audio/wav",
                ".mp3" => "audio/mpeg",
                ".m4a" => "audio/mp4",
                ".wma" => "audio/x-ms-wma",
                ".ogg" => "audio/ogg",
                ".opus" => "audio/opus",
                ".aac" => "audio/aac",
                ".flac" => "audio/flac",
                ".log" or ".txt" or ".out" or ".err" or ".trace" => "text/plain",
                ".json" => "application/json",
                ".jsonl" => "application/x-ndjson",
                ".csv" => "text/csv",
                _ => "application/octet-stream",
            };
        }

        public RemoteCommandResult ListTriage(string reqId, IReadOnlyDictionary<string, string> args)
        {
            if (string.IsNullOrWhiteSpace(portfolioRoot) || !Directory.Exists(portfolioRoot))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "portfolio-root-missing");
            }

            string project = GetArg(args, "project");
            string platformRaw = GetArg(args, "platform");
            if (!TryParsePlatform(platformRaw, out ManualTestPlatform platform))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-platform");
            }

            var filter = new InboxFilterCriteria
            {
                ProjectKey = project,
                Platform = platform,
                SortMode = InboxSortMode.Impact,
            };

            InboxWorkbenchSnapshot snap = scanner.Scan(portfolioRoot, filter);

            var approvals = snap.SpecApprovals
                .OrderByDescending(a => a.FreesCount).ThenByDescending(a => a.Priority).ThenByDescending(a => a.AgeDays).ThenBy(a => a.TicketRef, StringComparer.OrdinalIgnoreCase)
                .Select(a => new
                {
                    repo = a.Repo, id = a.TicketId, ticketRef = a.TicketRef, title = a.Title,
                    summaryLine = a.SummaryLine, whatItIs = a.WhatItIs, whoNeedsIt = a.WhoNeedsIt,
                    whatUserWillSee = a.WhatUserWillSee, notIncluded = a.NotIncluded, sizeAndRisk = a.SizeAndRisk,
                    openChoices = a.OpenChoices, updatedAtUtc = FormatIsoUtc(a.UpdatedAtUtc),
                    ageDays = Math.Round(a.AgeDays, 2), priority = a.Priority, freesCount = a.FreesCount,
                    unblockChain = a.UnblockChain, statusNote = a.StatusNote, questionBlockState = a.QuestionBlockState,
                }).ToList();

            var questions = snap.QuestionGroups
                .OrderByDescending(g => g.TotalFreesCount).ThenByDescending(g => g.MaxPriority).ThenByDescending(g => g.MaxAgeDays).ThenBy(g => g.ShareKey, StringComparer.Ordinal)
                .Select(g => new
                {
                    shareKey = g.ShareKey, questionText = g.QuestionText, isShared = g.IsShared,
                    freesCount = g.TotalFreesCount, unblockChain = g.UnblockChain, maxPriority = g.MaxPriority,
                    oldestUtc = FormatIsoUtc(g.OldestUtc), maxAgeDays = Math.Round(g.MaxAgeDays, 2),
                    affectedTickets = g.AffectedTickets,
                    options = g.Options.Select(o => new { label = o.Label, consequence = o.Consequence, isRecommended = o.IsRecommended, rawText = o.RawText }).ToList(),
                    items = g.Items.Select(i => new { repo = i.Repo, id = i.TicketId, ticketRef = i.TicketRef, title = i.Title, updatedAtUtc = FormatIsoUtc(i.UpdatedAtUtc), freesCount = i.FreesCount }).ToList(),
                }).ToList();

            var ownerActions = snap.OwnerSittings
                .SelectMany(s => s.Items.Select(item => new { Sitting = s, Item = item }))
                .OrderByDescending(x => x.Item.FreesCount).ThenByDescending(x => x.Item.Priority).ThenByDescending(x => x.Item.AgeDays).ThenBy(x => x.Item.TicketRef, StringComparer.OrdinalIgnoreCase)
                .Select(x => new
                {
                    repo = x.Item.Repo, id = x.Item.TicketId, ticketRef = x.Item.TicketRef, title = x.Item.Title,
                    status = x.Item.Status, sittingKey = x.Sitting.SittingKey, sittingTitle = x.Sitting.SittingTitle,
                    primaryActionText = x.Item.PrimaryActionText, actionTexts = x.Item.ActionTexts,
                    ownerClassWhy = x.Item.OwnerClassWhy, notBeforeDate = x.Item.NotBeforeDate,
                    isNotYetDue = x.Item.IsNotYetDue, isDeferred = x.Item.IsDeferred,
                    updatedAtUtc = FormatIsoUtc(x.Item.UpdatedAtUtc), ageDays = Math.Round(x.Item.AgeDays, 2),
                    priority = x.Item.Priority, freesCount = x.Item.FreesCount, unblockChain = x.Item.UnblockChain,
                }).ToList();

            var deviceTests = snap.ManualTests
                .OrderByDescending(m => m.FreesCount).ThenByDescending(m => m.Priority).ThenByDescending(m => m.AgeDays).ThenBy(m => m.TicketRef, StringComparer.OrdinalIgnoreCase)
                .Select(m => new
                {
                    repo = m.Repo, id = m.TicketId, ticketRef = m.TicketRef, title = m.Title,
                    platform = m.Platform.ToString().ToLowerInvariant(), deviceChecks = m.DeviceChecks,
                    updatedAtUtc = FormatIsoUtc(m.UpdatedAtUtc), ageDays = Math.Round(m.AgeDays, 2),
                    priority = m.Priority, freesCount = m.FreesCount, unblockChain = m.UnblockChain,
                    buildHintPath = m.BuildHintPath,
                }).ToList();

            var counts = new
            {
                approvals = snap.Counts.SpecApprovals, questions = snap.Counts.Questions,
                questionTickets = snap.Counts.QuestionTickets, ownerActions = snap.Counts.OwnerActions,
                deferredOwnerActions = snap.Counts.DeferredOwnerActions, deviceTests = snap.Counts.ManualTests,
                externalWaits = snap.Counts.ExternalWaits, stalledTickets = snap.Counts.StalledTickets,
                totalWaiting = snap.Counts.TotalWaiting,
            };

            string SerializeList(bool isTruncated) => JsonSerializer.Serialize(new
            {
                capturedAtUtc = snap.CapturedAtUtc.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture),
                project,
                platform = platform.ToString().ToLowerInvariant(),
                truncated = isTruncated,
                counts,
                approvals,
                questions,
                ownerActions,
                deviceTests,
            }, RemoteJson.Options);

            bool truncated = false;
            string json = SerializeList(false);
            while (Encoding.UTF8.GetByteCount(json) > SafePayloadBudgetBytes)
            {
                truncated = true;
                if (deviceTests.Count > 0 && deviceTests.Count >= ownerActions.Count && deviceTests.Count >= questions.Count && deviceTests.Count >= approvals.Count)
                    deviceTests.RemoveAt(deviceTests.Count - 1);
                else if (ownerActions.Count > 0 && ownerActions.Count >= questions.Count && ownerActions.Count >= approvals.Count)
                    ownerActions.RemoveAt(ownerActions.Count - 1);
                else if (questions.Count > 0 && questions.Count >= approvals.Count)
                    questions.RemoveAt(questions.Count - 1);
                else if (approvals.Count > 0)
                    approvals.RemoveAt(approvals.Count - 1);
                else
                    break;
                json = SerializeList(truncated);
            }

            return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", json);
        }

        public RemoteCommandResult ReadTicketReader(string reqId, IReadOnlyDictionary<string, string> args)
        {
            string project = GetArg(args, "project");
            string id = GetArg(args, "id");
            int maxPasses = DefaultMaxTimelinePasses;
            string maxPassesRaw = GetArg(args, "max-passes");
            if (maxPassesRaw.Length > 0)
            {
                if (!int.TryParse(maxPassesRaw, NumberStyles.None, CultureInfo.InvariantCulture, out int parsedMax) || parsedMax < 1)
                {
                    return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-max-passes");
                }
                maxPasses = Math.Min(parsedMax, MaxTimelinePasses);
            }

            string? specPath = ResolveTicketSpecPath(project, id);
            if (string.IsNullOrEmpty(specPath) || !File.Exists(specPath))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "target-missing");
            }

            TicketLedgerMeta meta = ReadLedgerMeta(project, id, specPath);
            string markdown = RemoteFileIo.ReadAllTextShared(specPath);

            IReadOnlyList<TicketAttachmentItem> discovered = TicketAttachmentService.Discover(specPath, markdown);
            string attachmentsDir = TicketAttachmentService.GetAttachmentsFolder(specPath);
            var attachments = discovered.Select(a => new
            {
                name = a.DisplayName,
                kind = a.Kind.ToString().ToLowerInvariant(),
                mimeType = MimeTypeOf(a.DisplayName),
                sizeBytes = a.SizeBytes,
                sizeDisplay = a.SizeDisplay,
                lastWriteTimeUtc = a.LastWriteTimeUtc.HasValue
                    ? new DateTimeOffset(DateTime.SpecifyKind(a.LastWriteTimeUtc.Value, DateTimeKind.Utc)).ToString("O", CultureInfo.InvariantCulture)
                    : null,
                exists = a.Exists,
                canFetch = a.Exists
                    && a.SizeBytes <= MaxAttachmentFileBytes
                    && ValidateSafeFileName(a.DisplayName, out _, out _)
                    && IsSafeAttachmentPath(attachmentsDir, a.ResolvedPath),
            }).ToList();

            var timelineService = new TicketTimelineService(portfolioRoot);
            TicketTimelineSummary timelineSummary = timelineService.Load(project, id, meta.FormerIds, TicketTimelineOrder.NewestFirst);
            var passItems = timelineSummary.Entries
                .Take(maxPasses)
                .Select(e => new
                {
                    timestamp = e.Timestamp.HasValue
                        ? e.Timestamp.Value.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture)
                        : e.TimestampText,
                    passId = e.PassId,
                    provider = e.Provider,
                    model = e.Model,
                    statusBefore = e.StatusBefore,
                    statusAfter = e.StatusAfter,
                    outcome = e.Outcome,
                    durationSeconds = Math.Round(e.DurationSeconds, 1),
                    costUsd = e.CostUsd,
                    exitCode = e.ExitCode,
                    failed = e.Failed,
                    advanced = e.Advanced,
                    note = e.Note,
                })
                .ToList();

            var timeline = new
            {
                totalPasses = timelineSummary.TotalPasses,
                shownPasses = passItems.Count,
                totalDurationSeconds = Math.Round(timelineSummary.TotalDurationSeconds, 1),
                warningBadge = timelineSummary.WarningBadge,
                warningText = timelineSummary.WarningText,
                entries = passItems,
            };

            bool truncated = false;
            string probeJson = SerializeReaderPayload(project, id, meta, false, string.Empty, attachments, timeline);
            int overhead = Encoding.UTF8.GetByteCount(probeJson);
            int contentBudget = Math.Min(MaxSpecReaderContentBytes, Math.Max(0, SafePayloadBudgetBytes - overhead));
            string boundedContent = markdown;
            if (Encoding.UTF8.GetByteCount(boundedContent) > contentBudget)
            {
                truncated = true;
                boundedContent = TruncateUtf8(boundedContent, contentBudget);
            }

            string json = SerializeReaderPayload(project, id, meta, truncated, boundedContent, attachments, timeline);
            while (Encoding.UTF8.GetByteCount(json) > SafePayloadBudgetBytes && boundedContent.Length > 0)
            {
                truncated = true;
                int shrink = Math.Max(0, boundedContent.Length - Math.Max(64, boundedContent.Length / 8));
                boundedContent = boundedContent.Substring(0, shrink);
                json = SerializeReaderPayload(project, id, meta, truncated, boundedContent, attachments, timeline);
            }

            return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", json);
        }

        public RemoteCommandResult ReadTicketAttachment(string reqId, IReadOnlyDictionary<string, string> args)
        {
            string project = GetArg(args, "project");
            string id = GetArg(args, "id");
            string rawName = GetArg(args, "name");

            if (!ValidateSafeFileName(rawName, out string safeName, out string nameReason))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, nameReason);
            }

            long offset = 0;
            string offsetRaw = GetArg(args, "offset");
            if (offsetRaw.Length > 0)
            {
                if (!long.TryParse(offsetRaw, NumberStyles.None, CultureInfo.InvariantCulture, out offset) || offset < 0)
                {
                    return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-offset");
                }
            }

            int maxBytes = MaxAttachmentChunkRawBytes;
            string maxRaw = GetArg(args, "max-bytes");
            if (maxRaw.Length > 0)
            {
                if (!int.TryParse(maxRaw, NumberStyles.None, CultureInfo.InvariantCulture, out int parsedMaxBytes) || parsedMaxBytes < 1)
                {
                    return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-max-bytes");
                }
                maxBytes = Math.Min(parsedMaxBytes, MaxAttachmentChunkRawBytes);
            }

            string? specPath = ResolveTicketSpecPath(project, id);
            if (string.IsNullOrEmpty(specPath) || !File.Exists(specPath))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "target-missing");
            }

            string attachmentsDir = Path.GetFullPath(TicketAttachmentService.GetAttachmentsFolder(specPath));
            string fullPath = Path.GetFullPath(Path.Combine(attachmentsDir, safeName));
            if (!IsSafeAttachmentPath(attachmentsDir, fullPath))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "path-traversal-refused");
            }

            if (!File.Exists(fullPath))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "target-missing");
            }

            var info = new FileInfo(fullPath);
            if (info.Length > MaxAttachmentFileBytes)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Refused, "attachment-too-large");
            }

            byte[] allBytes = RemoteFileIo.ReadAllBytesShared(fullPath);
            if (offset > allBytes.LongLength)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-offset");
            }

            string sha256 = Convert.ToHexString(SHA256.HashData(allBytes)).ToLowerInvariant();
            int start = (int)offset;
            int length = (int)Math.Min(maxBytes, allBytes.LongLength - start);
            string dataBase64 = Convert.ToBase64String(allBytes, start, length);
            bool hasMore = start + length < allBytes.Length;

            var payload = new
            {
                project,
                id,
                name = safeName,
                mimeType = MimeTypeOf(safeName),
                kind = TicketAttachmentService.ClassifyExtension(safeName).ToString().ToLowerInvariant(),
                totalBytes = allBytes.LongLength,
                offset = start,
                length,
                hasMore,
                truncated = hasMore,
                sha256,
                dataBase64,
            };

            return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", JsonSerializer.Serialize(payload, RemoteJson.Options));
        }

        public async Task<RemoteCommandResult> ShowStructuredReportAsync(string reqId, string reportName, CancellationToken ct = default)
        {
            string name = (reportName ?? string.Empty).Trim().ToLowerInvariant();
            if (string.Equals(name, "daily-watch", StringComparison.Ordinal))
            {
                DailyWatchFeedSnapshot snap = dailyWatchReader.Read(portfolioRoot, clock());
                var categories = DailyWatchFeedSnapshot.AllCategories.Select(cat =>
                {
                    IReadOnlyList<HealthAlertCard> list = snap.AlertsByCategory.TryGetValue(cat, out IReadOnlyList<HealthAlertCard>? found)
                        ? found
                        : Array.Empty<HealthAlertCard>();
                    return new
                    {
                        category = cat.ToString(),
                        count = list.Count,
                        alerts = list.Select(a => new
                        {
                            dedupKey = a.DedupKey,
                            repo = a.RepoKey,
                            productChannel = a.ProductChannel,
                            title = a.Title,
                            detail = a.Detail,
                            severity = a.Severity.ToString().ToLowerInvariant(),
                            ageDays = a.AgeDays,
                            isNewToday = a.IsNewToday,
                            sourceFeed = a.SourceFeed,
                            linkedTickets = a.LinkedTickets.Select(t => new
                            {
                                repo = t.RepoKey,
                                id = t.TicketId,
                                status = t.Status,
                                note = t.Note,
                            }).ToList(),
                        }).ToList(),
                    };
                }).ToList();

                var payload = new
                {
                    name,
                    evaluatedAtUtc = snap.EvaluatedAt.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture),
                    freshness = new
                    {
                        hasRunRecord = snap.Freshness.HasRunRecord,
                        hasStateSummary = snap.Freshness.HasStateSummary,
                        isOverdue = snap.Freshness.IsOverdue,
                        isMissingRecord = snap.Freshness.IsMissingRecord,
                        wholeHoursSinceFinished = snap.Freshness.WholeHoursSinceFinished,
                        exitCode = snap.Freshness.ExitCode,
                        summaryLine = snap.Freshness.SummaryLine,
                    },
                    counts = new
                    {
                        totalAlerts = snap.Alerts.Count,
                        critical = snap.Alerts.Count(a => a.Severity == HealthAlertSeverity.Critical),
                        warning = snap.Alerts.Count(a => a.Severity == HealthAlertSeverity.Warning),
                        info = snap.Alerts.Count(a => a.Severity == HealthAlertSeverity.Info),
                        unreadableSources = snap.UnreadableSources.Count,
                    },
                    categories,
                    unreadableSources = snap.UnreadableSources.Select(u => new
                    {
                        sourceKey = u.SourceKey,
                        sourceName = u.SourceName,
                        status = u.Status.ToString().ToLowerInvariant(),
                        reason = u.Reason,
                    }).ToList(),
                    ledgerBehind = snap.LedgerBehind,
                    recentChanges = snap.RecentChanges,
                    limits = snap.Limits,
                };
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", JsonSerializer.Serialize(payload, RemoteJson.Options));
            }

            if (string.Equals(name, "nightly", StringComparison.Ordinal))
            {
                NightlyStateSnapshot snap = nightlyReader.Read(portfolioRoot, clock());
                var rows = snap.Rows.Select(r => new
                {
                    repo = r.RepoKey,
                    state = r.State.ToString().ToLowerInvariant(),
                    isStale = r.IsStale,
                    isLastResultRed = r.IsLastResultRed,
                    awaitingNextNightRun = r.IsAwaitingNextNightRun,
                    lastRunAtUtc = FormatIsoUtc(r.LastRunAt),
                    redSinceUtc = FormatIsoUtc(r.RedSince),
                    redStreakHours = r.RedStreak.HasValue ? Math.Round(r.RedStreak.Value.TotalHours, 1) : (double?)null,
                    ticketId = r.TicketId,
                    statusSummary = r.StatusSummary,
                    failures = r.Failures,
                    diagnostic = r.Diagnostic,
                }).ToList();

                var payload = new
                {
                    name,
                    evaluatedAtUtc = snap.EvaluatedAt.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture),
                    fileExists = snap.FileExists,
                    isUnreadable = snap.IsUnreadable,
                    unreadableReason = snap.UnreadableReason,
                    counts = new
                    {
                        total = snap.Rows.Count,
                        green = snap.Rows.Count(r => r.State == NightlyRunState.Green),
                        red = snap.Rows.Count(r => r.State == NightlyRunState.Red),
                        stale = snap.Rows.Count(r => r.State == NightlyRunState.Stale),
                        running = snap.Rows.Count(r => r.State == NightlyRunState.Running || r.State == NightlyRunState.StuckRunning),
                        warnings = snap.Warnings.Count,
                    },
                    rows,
                    warnings = snap.Warnings.Select(w => new
                    {
                        sourceKey = w.SourceKey,
                        sourceName = w.SourceName,
                        status = w.Status.ToString().ToLowerInvariant(),
                        reason = w.Reason,
                    }).ToList(),
                };
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", JsonSerializer.Serialize(payload, RemoteJson.Options));
            }

            if (string.Equals(name, "releases", StringComparison.Ordinal))
            {
                if (dataService == null)
                {
                    return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
                }

                PortfolioReleasesSnapshot rel = await dataService.GetReleasesAsync(probe: false, ct).ConfigureAwait(false);
                var repos = rel.Repos.Select(r => new
                {
                    key = r.Key,
                    currentRelease = r.CurrentRelease,
                    hasLedger = r.HasLedger,
                    lastBuild = r.LastBuild,
                    lastBuildAt = r.LastBuildAt,
                    unpublished = r.Unpublished,
                    warnings = r.Warnings,
                    errorText = r.ErrorText,
                    channels = r.Channels.Values.OrderBy(c => c.Kind, StringComparer.Ordinal).Select(c => new
                    {
                        kind = c.Kind,
                        text = c.Text,
                        severity = c.Severity,
                        statusBadge = string.IsNullOrEmpty(c.StatusBadge)
                            ? PortfolioReleaseChannelCell.BadgeForSeverity(c.Severity)
                            : c.StatusBadge,
                    }).ToList(),
                }).ToList();

                var payload = new
                {
                    name,
                    ok = rel.Ok,
                    errorText = rel.ErrorText,
                    readAtUtc = rel.ReadAtUtc.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture),
                    probed = rel.Probed,
                    summary = rel.BuildProbeSummary(),
                    repoCount = repos.Count,
                    repos,
                };
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", JsonSerializer.Serialize(payload, RemoteJson.Options));
            }

            return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-report-name");
        }

        public async Task<RemoteCommandResult> DecideApprovalAsync(
            string reqId,
            IReadOnlyDictionary<string, string> args,
            CancellationToken ct = default)
        {
            if (decisionService == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            }

            string approvalTarget = GetArg(args, "approval");
            if (IsBatchApprovalTarget(approvalTarget))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "batch-approval-forbidden");
            }

            string decision = GetArg(args, "decision").ToLowerInvariant();
            string project = GetArg(args, "project");
            string feedback = GetArg(args, "feedback");
            string reason = GetArg(args, "reason");
            string note = GetArg(args, "note");
            string expectedRaw = GetArg(args, "expected-updated-at");

            if (string.Equals(decision, "request-changes", StringComparison.Ordinal))
            {
                string effectiveFeedback = feedback.Length > 0 ? feedback : note;
                if (effectiveFeedback.Length == 0)
                {
                    return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "feedback-required");
                }
                feedback = effectiveFeedback;
            }
            else if (string.Equals(decision, "reject", StringComparison.Ordinal) ||
                     string.Equals(decision, "decline", StringComparison.Ordinal))
            {
                string effectiveReason = reason.Length > 0 ? reason : note;
                if (effectiveReason.Length == 0)
                {
                    return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "reason-required");
                }
                reason = effectiveReason;
            }
            else if (!string.Equals(decision, "approve", StringComparison.Ordinal))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-decision");
            }

            if (!TryParseOptionalUtc(expectedRaw, out DateTimeOffset? expectedUtc))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-expected-updated-at");
            }

            InboxWorkbenchSnapshot snap = scanner.Scan(portfolioRoot, new InboxFilterCriteria { ProjectKey = project });
            SpecApprovalCardItem? item = FindApprovalItem(snap.SpecApprovals, approvalTarget, project, out bool ambiguous);
            if (ambiguous)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "ambiguous-approval");
            }
            if (item == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "target-missing");
            }

            if (expectedUtc.HasValue && IsStale(item.UpdatedAtUtc, expectedUtc.Value))
            {
                return CreateStaleResult(reqId, "stale-approval", item.TicketRef, expectedUtc.Value, item.UpdatedAtUtc);
            }

            InboxSpecFingerprint? fp = TryCaptureFingerprint(item.SpecPath);
            InboxDecisionResult res;
            if (string.Equals(decision, "approve", StringComparison.Ordinal))
            {
                res = await decisionService.ApproveSpecAsync(
                    item,
                    ownerWords: note.Length > 0 ? note : null,
                    expectedFingerprint: fp,
                    ct: ct).ConfigureAwait(false);
            }
            else if (string.Equals(decision, "request-changes", StringComparison.Ordinal))
            {
                res = await decisionService.RequestSpecChangesAsync(
                    item,
                    feedback,
                    expectedFingerprint: fp,
                    ct: ct).ConfigureAwait(false);
            }
            else
            {
                res = await decisionService.RejectSpecAsync(
                    item,
                    reason,
                    expectedFingerprint: fp,
                    ct: ct).ConfigureAwait(false);
            }

            if (res.ConflictDetected)
            {
                return CreateStaleResult(reqId, "stale-approval", item.TicketRef, expectedUtc, item.UpdatedAtUtc);
            }

            if (res.Success) NotifyMutationApplied();
            return MapDecisionResult(reqId, decision, res);
        }

        public async Task<RemoteCommandResult> AnswerQuizAsync(
            string reqId,
            IReadOnlyDictionary<string, string> args,
            CancellationToken ct = default)
        {
            if (decisionService == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            }

            string questionTarget = GetArg(args, "question");
            string answer = GetArg(args, "answer");
            string reason = GetArg(args, "reason");
            string project = GetArg(args, "project");

            if (questionTarget.Length == 0)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "missing-arg-question");
            }
            if (answer.Length == 0)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "missing-arg-answer");
            }

            InboxWorkbenchSnapshot snap = scanner.Scan(portfolioRoot, new InboxFilterCriteria());
            SharedQuizQuestionGroup? group = FindQuestionGroup(snap.QuestionGroups, questionTarget, project, out bool ambiguous);
            if (ambiguous)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "ambiguous-question");
            }
            if (group == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "target-missing");
            }

            SharedQuestionDecisionResult groupRes = await decisionService.AnswerSharedQuestionGroupAsync(
                group,
                answer,
                reason: reason.Length > 0 ? reason : null,
                ct: ct).ConfigureAwait(false);

            var payload = new
            {
                shareKey = groupRes.ShareKey,
                affectedTickets = group.AffectedTickets,
                allSucceeded = groupRes.AllSucceeded,
                message = groupRes.Message,
                results = groupRes.TicketResults.Select(r => new
                {
                    ticketRef = r.TicketRef,
                    success = r.Success,
                    targetStatus = r.TargetStatus,
                    message = r.Message,
                }).ToList(),
            };

            string json = JsonSerializer.Serialize(payload, RemoteJson.Options);
            if (groupRes.AllSucceeded || groupRes.TicketResults.Any(r => r.Success))
            {
                NotifyMutationApplied();
            }
            if (groupRes.AllSucceeded)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", json);
            }
            return RemoteCommandResult.Create(reqId, RemoteOutcome.Failed, RemoteRedactor.RedactText(groupRes.Message), json);
        }

        public async Task<RemoteCommandResult> DecideOwnerActionAsync(
            string reqId,
            IReadOnlyDictionary<string, string> args,
            CancellationToken ct = default)
        {
            if (decisionService == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            }

            string target = GetArg(args, "target");
            string decision = GetArg(args, "decision").ToLowerInvariant();
            string observed = GetArg(args, "observed");
            string note = GetArg(args, "note");
            string actionText = GetArg(args, "action");
            string expectedRaw = GetArg(args, "expected-updated-at");

            if (string.Equals(decision, "defer", StringComparison.Ordinal))
            {
                InboxDecisionResult deferRes = await decisionService.DeferOwnerActionAsync(target, ct).ConfigureAwait(false);
                if (deferRes.Success) NotifyMutationApplied();
                return MapDecisionResult(reqId, decision, deferRes);
            }

            if (!string.Equals(decision, "done", StringComparison.Ordinal))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-decision");
            }

            string effectiveObserved = observed.Length > 0 ? observed : note;
            if (effectiveObserved.Length == 0)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "observed-required");
            }

            if (!TryParseOptionalUtc(expectedRaw, out DateTimeOffset? expectedUtc))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-expected-updated-at");
            }

            InboxWorkbenchSnapshot snap = scanner.Scan(portfolioRoot, new InboxFilterCriteria
            {
                IncludeDeferredOwnerActions = true,
                IncludeNotYetDueOwnerActions = true,
            });
            List<OwnerActionItem> allItems = snap.OwnerSittings.SelectMany(s => s.Items).ToList();
            OwnerActionItem? item = FindOwnerActionItem(allItems, target, out bool ambiguous);
            if (ambiguous)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "ambiguous-owner-action");
            }
            if (item == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "target-missing");
            }

            if (expectedUtc.HasValue && IsStale(item.UpdatedAtUtc, expectedUtc.Value))
            {
                return CreateStaleResult(reqId, "stale-owner-action", item.TicketRef, expectedUtc.Value, item.UpdatedAtUtc);
            }

            InboxSpecFingerprint? fp = TryCaptureFingerprint(item.SpecPath);
            InboxDecisionResult res = await decisionService.CompleteOwnerActionAsync(
                item,
                effectiveObserved,
                actionText: actionText.Length > 0 ? actionText : null,
                expectedFingerprint: fp,
                ct: ct).ConfigureAwait(false);

            if (res.ConflictDetected)
            {
                return CreateStaleResult(reqId, "stale-owner-action", item.TicketRef, expectedUtc, item.UpdatedAtUtc);
            }

            if (res.Success) NotifyMutationApplied();
            return MapDecisionResult(reqId, decision, res);
        }

        public async Task<RemoteCommandResult> DecideDeviceTestAsync(
            string reqId,
            IReadOnlyDictionary<string, string> args,
            CancellationToken ct = default)
        {
            if (decisionService == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "service-not-available");
            }

            string project = GetArg(args, "project");
            string id = GetArg(args, "id");
            string decision = GetArg(args, "decision").ToLowerInvariant();
            string note = GetArg(args, "note");
            string screenshotBase64 = GetArg(args, "screenshot-base64");
            string screenshotName = GetArg(args, "screenshot-name");
            string expectedRaw = GetArg(args, "expected-updated-at");

            if (!string.Equals(decision, "pass", StringComparison.Ordinal) &&
                !string.Equals(decision, "fail", StringComparison.Ordinal))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-decision");
            }

            if (!TryParseOptionalUtc(expectedRaw, out DateTimeOffset? expectedUtc))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-expected-updated-at");
            }

            string validatedBaseName = string.Empty;
            if (screenshotName.Length > 0 && !ValidateSafeFileName(screenshotName, out validatedBaseName, out string nameReason))
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, nameReason);
            }

            byte[]? screenshotBytes = null;
            string screenshotExt = string.Empty;
            if (screenshotBase64.Length > 0)
            {
                try
                {
                    screenshotBytes = Convert.FromBase64String(screenshotBase64);
                }
                catch (FormatException)
                {
                    return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-screenshot-base64");
                }

                if (screenshotBytes.Length == 0 || screenshotBytes.Length > MaxScreenshotDecodedBytes)
                {
                    return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-screenshot-size");
                }

                screenshotExt = DetectImageExtension(screenshotBytes);
                if (screenshotExt.Length == 0)
                {
                    return RemoteCommandResult.Create(reqId, RemoteOutcome.BadArgument, "invalid-screenshot-format");
                }
            }

            InboxWorkbenchSnapshot snap = scanner.Scan(portfolioRoot, new InboxFilterCriteria { ProjectKey = project });
            ManualDeviceTestItem? item = snap.ManualTests.FirstOrDefault(m =>
                string.Equals(m.Repo, project, StringComparison.OrdinalIgnoreCase) &&
                string.Equals(m.TicketId, id, StringComparison.OrdinalIgnoreCase));
            if (item == null)
            {
                return RemoteCommandResult.Create(reqId, RemoteOutcome.Busy, "target-missing");
            }

            if (expectedUtc.HasValue && IsStale(item.UpdatedAtUtc, expectedUtc.Value))
            {
                return CreateStaleResult(reqId, "stale-device-test", item.TicketRef, expectedUtc.Value, item.UpdatedAtUtc);
            }

            string? tempDir = null;
            List<string>? attachmentPaths = null;
            try
            {
                if (screenshotBytes != null)
                {
                    string fileName = BuildScreenshotFileName(validatedBaseName, screenshotExt);
                    tempDir = Path.Combine(Path.GetTempPath(), "pqshell-dt-" + Guid.NewGuid().ToString("N"));
                    Directory.CreateDirectory(tempDir);
                    string tempFile = Path.Combine(tempDir, fileName);
                    RemoteFileIo.WriteAllBytesAtomic(tempFile, screenshotBytes);
                    attachmentPaths = new List<string> { tempFile };
                }

                InboxSpecFingerprint? fp = TryCaptureFingerprint(item.SpecPath);
                InboxDecisionResult res;
                if (string.Equals(decision, "pass", StringComparison.Ordinal))
                {
                    res = await decisionService.RecordManualTestPassAsync(
                        item,
                        notes: note.Length > 0 ? note : null,
                        attachmentSourcePaths: attachmentPaths,
                        expectedFingerprint: fp,
                        ct: ct).ConfigureAwait(false);
                }
                else
                {
                    string effectiveNotes = note.Length > 0
                        ? note
                        : (screenshotBytes != null ? "Failed on device (screenshot attached)" : "Failed on device");
                    res = await decisionService.RecordManualTestFailAsync(
                        item,
                        effectiveNotes,
                        attachmentSourcePaths: attachmentPaths,
                        expectedFingerprint: fp,
                        ct: ct).ConfigureAwait(false);
                }

                if (res.ConflictDetected)
                {
                    return CreateStaleResult(reqId, "stale-device-test", item.TicketRef, expectedUtc, item.UpdatedAtUtc);
                }

                var copiedNames = (res.SpecWrite?.CopiedAttachmentPaths ?? Array.Empty<string>())
                    .Select(p => Path.GetFileName(p))
                    .ToList();
                var payload = new
                {
                    ticketRef = res.TicketRef,
                    decision,
                    success = res.Success,
                    targetStatus = res.TargetStatus,
                    message = res.Message,
                    copiedAttachments = copiedNames,
                    attachmentLinks = res.SpecWrite?.AttachmentMarkdownLinks ?? Array.Empty<string>(),
                };
                string json = JsonSerializer.Serialize(payload, RemoteJson.Options);
                if (res.Success) NotifyMutationApplied();
                return res.Success
                    ? RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", json)
                    : RemoteCommandResult.Create(reqId, RemoteOutcome.Failed, RemoteRedactor.RedactText(res.Message), json);
            }
            finally
            {
                if (!string.IsNullOrEmpty(tempDir))
                {
                    try { if (Directory.Exists(tempDir)) PqFileEngineBridge.DeleteDirectoryRecursive(tempDir, permanent: true, noUndo: true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
                }
            }
        }

        private string SerializeReaderPayload(
            string project,
            string id,
            TicketLedgerMeta meta,
            bool truncated,
            string content,
            object attachments,
            object timeline)
        {
            var payload = new
            {
                project,
                id,
                title = meta.Title,
                status = meta.Status,
                updatedAtUtc = FormatIsoUtc(meta.UpdatedAtUtc),
                truncated,
                content,
                attachments,
                timeline,
            };
            return JsonSerializer.Serialize(payload, RemoteJson.Options);
        }

        private string? ResolveTicketSpecPath(string project, string id)
        {
            if (string.IsNullOrWhiteSpace(project) || string.IsNullOrWhiteSpace(id)) return null;
            if (dataService != null)
            {
                string? fromService = dataService.FindTicketSpecPath(project, id);
                if (!string.IsNullOrEmpty(fromService) && File.Exists(fromService)) return Path.GetFullPath(fromService);
            }

            string? repoPath = FindRegisteredRepoPath(project);
            if (string.IsNullOrEmpty(repoPath) || !Directory.Exists(repoPath)) return null;

            string specsDir = ReadSpecsDir(repoPath);
            string journalPath = Path.Combine(repoPath, specsDir, "spec-catalog.jsonl");
            if (File.Exists(journalPath))
            {
                string raw = RemoteFileIo.ReadAllTextShared(journalPath);
                foreach (string line in raw.Split('\n'))
                {
                    string trim = line.Trim();
                    if (trim.Length == 0) continue;
                    try
                    {
                        using JsonDocument doc = JsonDocument.Parse(trim);
                        JsonElement el = doc.RootElement;
                        if (el.ValueKind != JsonValueKind.Object) continue;
                        if (!string.Equals(GetJsonString(el, "id"), id, StringComparison.OrdinalIgnoreCase)) continue;
                        string rel = GetJsonString(el, "file");
                        if (rel.Length == 0) rel = GetJsonString(el, "spec");
                        if (rel.Length > 0)
                        {
                            string candidate = Path.GetFullPath(Path.Combine(repoPath, rel.Replace('/', Path.DirectorySeparatorChar)));
                            if (File.Exists(candidate)) return candidate;
                        }
                    }
                    catch (JsonException)
                    {
                    }
                }
            }

            string planDir = Path.Combine(repoPath, specsDir);
            string[] searchDirs = { planDir, Path.Combine(planDir, "DONE") };
            foreach (string dir in searchDirs)
            {
                if (!Directory.Exists(dir)) continue;
                try
                {
                    foreach (string file in PqFileEngineBridge.ListFiles(dir, id + "_*.md"))
                    {
                        return Path.GetFullPath(file);
                    }
                }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
            return null;
        }

        private string? FindRegisteredRepoPath(string project)
        {
            if (string.IsNullOrWhiteSpace(portfolioRoot)) return null;
            string reposJson = Path.Combine(portfolioRoot, "repos.json");
            if (!File.Exists(reposJson)) return null;
            try
            {
                using JsonDocument doc = JsonDocument.Parse(RemoteFileIo.ReadAllTextShared(reposJson));
                if (doc.RootElement.ValueKind != JsonValueKind.Object) return null;
                if (!doc.RootElement.TryGetProperty("repos", out JsonElement arr) || arr.ValueKind != JsonValueKind.Array) return null;
                foreach (JsonElement r in arr.EnumerateArray())
                {
                    if (r.ValueKind != JsonValueKind.Object) continue;
                    if (string.Equals(GetJsonString(r, "key"), project, StringComparison.OrdinalIgnoreCase))
                    {
                        string path = GetJsonString(r, "path");
                        return path.Length > 0 ? path : null;
                    }
                }
            }
            catch (IOException) { }
            catch (JsonException) { }
            return null;
        }

        private static string ReadSpecsDir(string repoPath)
        {
            string profilePath = Path.Combine(repoPath, ".sza-profile.json");
            if (!File.Exists(profilePath)) return "PLAN";
            try
            {
                using JsonDocument doc = JsonDocument.Parse(RemoteFileIo.ReadAllTextShared(profilePath));
                if (doc.RootElement.TryGetProperty("paths", out JsonElement paths) && paths.ValueKind == JsonValueKind.Object)
                {
                    string specsDir = GetJsonString(paths, "specsDir");
                    if (specsDir.Length > 0) return specsDir;
                }
            }
            catch (IOException) { }
            catch (JsonException) { }
            return "PLAN";
        }

        private TicketLedgerMeta ReadLedgerMeta(string project, string id, string specPath)
        {
            var meta = new TicketLedgerMeta
            {
                Title = Path.GetFileNameWithoutExtension(specPath),
            };

            string? repoPath = FindRegisteredRepoPath(project);
            if (string.IsNullOrEmpty(repoPath)) return meta;

            string specsDir = ReadSpecsDir(repoPath);
            string journalPath = Path.Combine(repoPath, specsDir, "spec-catalog.jsonl");
            if (!File.Exists(journalPath)) return meta;

            try
            {
                string raw = RemoteFileIo.ReadAllTextShared(journalPath);
                foreach (string line in raw.Split('\n'))
                {
                    string trim = line.Trim();
                    if (trim.Length == 0) continue;
                    try
                    {
                        using JsonDocument doc = JsonDocument.Parse(trim);
                        JsonElement el = doc.RootElement;
                        if (el.ValueKind != JsonValueKind.Object) continue;
                        if (!string.Equals(GetJsonString(el, "id"), id, StringComparison.OrdinalIgnoreCase)) continue;
                        string title = GetJsonString(el, "title");
                        if (title.Length == 0) title = GetJsonString(el, "name");
                        if (title.Length > 0) meta.Title = title;
                        meta.Status = GetJsonString(el, "status");
                        string updatedRaw = GetJsonString(el, "updated");
                        if (TryParseOptionalUtc(updatedRaw, out DateTimeOffset? dto)) meta.UpdatedAtUtc = dto;
                        if (el.TryGetProperty("formerIds", out JsonElement fArr) && fArr.ValueKind == JsonValueKind.Array)
                        {
                            foreach (JsonElement f in fArr.EnumerateArray())
                            {
                                if (f.ValueKind == JsonValueKind.String)
                                {
                                    string fid = (f.GetString() ?? string.Empty).Trim();
                                    if (fid.Length > 0) meta.FormerIds.Add(fid);
                                }
                            }
                        }
                        break;
                    }
                    catch (JsonException) { }
                }
            }
            catch (IOException) { }
            return meta;
        }

        private static SpecApprovalCardItem? FindApprovalItem(
            IReadOnlyList<SpecApprovalCardItem> items,
            string target,
            string projectFilter,
            out bool ambiguous)
        {
            ambiguous = false;
            string clean = (target ?? string.Empty).Trim();
            if (clean.Length == 0) return null;

            SpecApprovalCardItem? exactRef = items.FirstOrDefault(a => string.Equals(a.TicketRef, clean, StringComparison.OrdinalIgnoreCase));
            if (exactRef != null) return exactRef;

            if (projectFilter.Length > 0)
            {
                string combined = projectFilter + ":" + clean;
                SpecApprovalCardItem? byCombined = items.FirstOrDefault(a => string.Equals(a.TicketRef, combined, StringComparison.OrdinalIgnoreCase));
                if (byCombined != null) return byCombined;
            }

            List<SpecApprovalCardItem> byId = items.Where(a => string.Equals(a.TicketId, clean, StringComparison.OrdinalIgnoreCase)).ToList();
            if (byId.Count == 1) return byId[0];
            if (byId.Count > 1) ambiguous = true;
            return null;
        }

        private static SharedQuizQuestionGroup? FindQuestionGroup(
            IReadOnlyList<SharedQuizQuestionGroup> groups,
            string target,
            string projectFilter,
            out bool ambiguous)
        {
            ambiguous = false;
            string clean = (target ?? string.Empty).Trim();
            if (clean.Length == 0) return null;

            SharedQuizQuestionGroup? exactKey = groups.FirstOrDefault(g => string.Equals(g.ShareKey, clean, StringComparison.OrdinalIgnoreCase));
            if (exactKey != null) return exactKey;

            string computedKey = InboxQuizSpecParser.ComputeShareKey(clean, Array.Empty<string>());
            if (computedKey.Length > 0)
            {
                SharedQuizQuestionGroup? byComputed = groups.FirstOrDefault(g => string.Equals(g.ShareKey, computedKey, StringComparison.OrdinalIgnoreCase));
                if (byComputed != null) return byComputed;
            }

            SharedQuizQuestionGroup? exactText = groups.FirstOrDefault(g => string.Equals(g.QuestionText, clean, StringComparison.OrdinalIgnoreCase));
            if (exactText != null) return exactText;

            string lookupRef = (clean.IndexOf(':') < 0 && projectFilter.Length > 0) ? (projectFilter + ":" + clean) : clean;
            List<SharedQuizQuestionGroup> byTicket = groups.Where(g => g.Items.Any(i =>
                string.Equals(i.TicketRef, lookupRef, StringComparison.OrdinalIgnoreCase) ||
                (clean.IndexOf(':') < 0 && projectFilter.Length == 0 && string.Equals(i.TicketId, clean, StringComparison.OrdinalIgnoreCase)))).ToList();

            if (byTicket.Count == 1) return byTicket[0];
            if (byTicket.Count > 1) ambiguous = true;
            return null;
        }

        private static OwnerActionItem? FindOwnerActionItem(
            IReadOnlyList<OwnerActionItem> items,
            string target,
            out bool ambiguous)
        {
            ambiguous = false;
            string clean = (target ?? string.Empty).Trim();
            if (clean.Length == 0) return null;

            OwnerActionItem? exactRef = items.FirstOrDefault(i => string.Equals(i.TicketRef, clean, StringComparison.OrdinalIgnoreCase));
            if (exactRef != null) return exactRef;

            List<OwnerActionItem> byId = items.Where(i => string.Equals(i.TicketId, clean, StringComparison.OrdinalIgnoreCase)).ToList();
            if (byId.Count == 1) return byId[0];
            if (byId.Count > 1) ambiguous = true;
            return null;
        }

        private static bool IsStale(DateTimeOffset? actualUtc, DateTimeOffset expectedUtc)
        {
            if (!actualUtc.HasValue) return true;
            return Math.Abs((actualUtc.Value.ToUniversalTime() - expectedUtc.ToUniversalTime()).TotalSeconds) > 1.0;
        }

        private static RemoteCommandResult CreateStaleResult(
            string reqId,
            string reason,
            string ticketRef,
            DateTimeOffset? expectedUtc,
            DateTimeOffset? actualUtc)
        {
            string data = JsonSerializer.Serialize(new
            {
                ticketRef,
                expectedUpdatedAtUtc = FormatIsoUtc(expectedUtc),
                actualUpdatedAtUtc = FormatIsoUtc(actualUtc),
            }, RemoteJson.Options);
            return RemoteCommandResult.Create(reqId, RemoteOutcome.Refused, reason, data);
        }

        private static RemoteCommandResult MapDecisionResult(string reqId, string decision, InboxDecisionResult res)
        {
            string data = JsonSerializer.Serialize(new
            {
                ticketRef = res.TicketRef,
                decision,
                success = res.Success,
                targetStatus = res.TargetStatus,
                message = res.Message,
            }, RemoteJson.Options);
            return res.Success
                ? RemoteCommandResult.Create(reqId, RemoteOutcome.Done, "ok", data)
                : RemoteCommandResult.Create(reqId, RemoteOutcome.Failed, RemoteRedactor.RedactText(res.Message), data);
        }

        private static InboxSpecFingerprint? TryCaptureFingerprint(string specPath)
        {
            if (string.IsNullOrWhiteSpace(specPath) || !File.Exists(specPath)) return null;
            try { return InboxQuizSpecWriter.CaptureFingerprint(specPath); }
            catch (IOException) { return null; }
            catch (UnauthorizedAccessException) { return null; }
        }

        private static string DetectImageExtension(byte[] bytes)
        {
            if (bytes.Length >= PngSignature.Length && StartsWith(bytes, PngSignature)) return ".png";
            if (bytes.Length >= JpegSignature.Length && StartsWith(bytes, JpegSignature)) return ".jpg";
            if (bytes.Length >= 12 && StartsWith(bytes, RiffSignature) &&
                bytes[8] == WebpSignature[0] && bytes[9] == WebpSignature[1] &&
                bytes[10] == WebpSignature[2] && bytes[11] == WebpSignature[3])
            {
                return ".webp";
            }
            return string.Empty;
        }

        private static bool StartsWith(byte[] data, byte[] prefix)
        {
            if (data.Length < prefix.Length) return false;
            for (int i = 0; i < prefix.Length; i++) if (data[i] != prefix[i]) return false;
            return true;
        }

        private string BuildScreenshotFileName(string validatedBaseName, string detectedExt)
        {
            if (validatedBaseName.Length == 0)
            {
                return "device-test-" + clock().ToUniversalTime().ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture) + detectedExt;
            }

            string ext = Path.GetExtension(validatedBaseName).ToLowerInvariant();
            bool extMatches = string.Equals(ext, detectedExt, StringComparison.OrdinalIgnoreCase)
                || (string.Equals(detectedExt, ".jpg", StringComparison.Ordinal) && string.Equals(ext, ".jpeg", StringComparison.Ordinal));
            if (extMatches) return validatedBaseName;

            string stem = Path.GetFileNameWithoutExtension(validatedBaseName);
            if (string.IsNullOrWhiteSpace(stem)) stem = "device-test";
            return stem + detectedExt;
        }

        private static bool TryParsePlatform(string raw, out ManualTestPlatform platform)
        {
            string norm = (raw ?? string.Empty).Trim().ToLowerInvariant();
            switch (norm)
            {
                case "":
                case "all":
                    platform = ManualTestPlatform.All;
                    return true;
                case "android":
                    platform = ManualTestPlatform.Android;
                    return true;
                case "windows":
                    platform = ManualTestPlatform.Windows;
                    return true;
                case "web":
                    platform = ManualTestPlatform.Web;
                    return true;
                case "other":
                    platform = ManualTestPlatform.Other;
                    return true;
                default:
                    platform = ManualTestPlatform.All;
                    return false;
            }
        }

        private static bool TryParseOptionalUtc(string raw, out DateTimeOffset? result)
        {
            result = null;
            if (string.IsNullOrWhiteSpace(raw)) return true;
            if (DateTimeOffset.TryParse(
                raw.Trim(),
                CultureInfo.InvariantCulture,
                DateTimeStyles.RoundtripKind | DateTimeStyles.AssumeUniversal,
                out DateTimeOffset parsed))
            {
                result = parsed.ToUniversalTime();
                return true;
            }
            return false;
        }

        private static string? FormatIsoUtc(DateTimeOffset? value)
            => value.HasValue ? value.Value.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture) : null;

        private static string GetArg(IReadOnlyDictionary<string, string> args, string name)
            => args.TryGetValue(name, out string? value) ? (value ?? string.Empty).Trim() : string.Empty;

        private static string GetJsonString(JsonElement obj, string prop)
        {
            if (obj.ValueKind != JsonValueKind.Object || !obj.TryGetProperty(prop, out JsonElement val)) return string.Empty;
            return val.ValueKind == JsonValueKind.String ? (val.GetString() ?? string.Empty).Trim() : string.Empty;
        }

        private static string TruncateUtf8(string text, int maxBytes)
        {
            if (string.IsNullOrEmpty(text) || maxBytes <= 0) return string.Empty;
            if (Encoding.UTF8.GetByteCount(text) <= maxBytes) return text;
            int len = Math.Min(text.Length, maxBytes);
            while (len > 0 && Encoding.UTF8.GetByteCount(text.Substring(0, len)) > maxBytes) len = Math.Max(0, len - 32);
            return text.Substring(0, len);
        }

        private sealed class TicketLedgerMeta
        {
            public string Title { get; set; } = string.Empty;
            public string Status { get; set; } = string.Empty;
            public DateTimeOffset? UpdatedAtUtc { get; set; }
            public List<string> FormerIds { get; } = new List<string>();
        }
    }
}
