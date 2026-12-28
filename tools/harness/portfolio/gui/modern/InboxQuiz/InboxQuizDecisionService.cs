#nullable enable
// CANONR-1032 (child 2/6 of CANONR-0937): immediate write-back coordinator over injectable
// IInboxCliRunner, routing all status moves exclusively through spec_catalog/update.ps1,
// deferrals through portfolio/owner-acts.ps1 -Defer, explicit external re-checks through
// spec_catalog/check-external-blocks.ps1 -Json, and stalled resumes through HoldTargetAsync / pq release.
// Zero WPF, zero WinForms, zero network, zero timers, zero batch-approval APIs.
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

namespace PQShell.Modern.InboxQuiz
{
    public sealed class InboxCliRequest
    {
        public string ScriptPath { get; init; } = string.Empty;
        public IReadOnlyList<string> Arguments { get; init; } = Array.Empty<string>();
        public string? WorkingDirectory { get; init; }
        public string? ProjectRoot { get; init; }
        public string? PortfolioRoot { get; init; }
        public IReadOnlyDictionary<string, string>? EnvironmentVariables { get; init; }
    }

    public sealed class InboxCliResult
    {
        public int ExitCode { get; init; }
        public string Output { get; init; } = string.Empty;
        public string ErrorOutput { get; init; } = string.Empty;
        public string CommandPreview { get; init; } = string.Empty;
        public bool Success => ExitCode == 0;
        public string Message => (!string.IsNullOrWhiteSpace(ErrorOutput) ? ErrorOutput : Output).Trim();
    }

    public interface IInboxCliRunner
    {
        Task<InboxCliResult> RunAsync(InboxCliRequest request, CancellationToken ct = default);
    }

    public sealed class DefaultInboxCliRunner : IInboxCliRunner
    {
        private static readonly Regex AnsiEscapeRegex = new Regex(@"\x1B\[[0-?]*[ -/]*[@-~]", RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex SwitchArgRegex = new Regex(@"^-[A-Za-z]+$", RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private readonly string? _pwshExeOverride;

        public DefaultInboxCliRunner(string? pwshExePath = null)
        {
            _pwshExeOverride = pwshExePath;
        }

        public async Task<InboxCliResult> RunAsync(InboxCliRequest request, CancellationToken ct = default)
        {
            if (request == null || string.IsNullOrWhiteSpace(request.ScriptPath))
            {
                return new InboxCliResult { ExitCode = 2, ErrorOutput = "Script path is required." };
            }

            string preview = string.Concat(Path.GetFileName(request.ScriptPath), " ", string.Join(" ", request.Arguments)).Trim();
            if (!File.Exists(request.ScriptPath))
            {
                return new InboxCliResult { ExitCode = -1, ErrorOutput = $"Script not found: {request.ScriptPath}", CommandPreview = preview };
            }

            var psi = new ProcessStartInfo
            {
                FileName = ResolvePwshExe(),
                WorkingDirectory = !string.IsNullOrWhiteSpace(request.WorkingDirectory)
                    ? request.WorkingDirectory
                    : (!string.IsNullOrWhiteSpace(request.ProjectRoot) ? request.ProjectRoot : (Path.GetDirectoryName(request.ScriptPath) ?? Environment.CurrentDirectory)),
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true,
                StandardOutputEncoding = new UTF8Encoding(false),
                StandardErrorEncoding = new UTF8Encoding(false),
            };
            psi.Environment["NO_COLOR"] = "1";
            if (!string.IsNullOrWhiteSpace(request.ProjectRoot)) psi.Environment["SZA_PROJECT_ROOT"] = request.ProjectRoot;
            if (!string.IsNullOrWhiteSpace(request.PortfolioRoot)) psi.Environment["SZA_PORTFOLIO_ROOT"] = request.PortfolioRoot;
            if (request.EnvironmentVariables != null)
            {
                foreach (KeyValuePair<string, string> kv in request.EnvironmentVariables)
                {
                    psi.Environment[kv.Key] = kv.Value;
                }
            }

            psi.ArgumentList.Add("-NoProfile");
            psi.ArgumentList.Add("-NonInteractive");
            psi.ArgumentList.Add("-OutputFormat");
            psi.ArgumentList.Add("Text");
            psi.ArgumentList.Add("-EncodedCommand");
            psi.ArgumentList.Add(BuildEncodedCommand(request.ScriptPath, request.Arguments));

            try
            {
                using Process? proc = Process.Start(psi);
                if (proc == null)
                {
                    return new InboxCliResult { ExitCode = -1, ErrorOutput = "Failed to start PowerShell process.", CommandPreview = preview };
                }

                proc.StandardInput.Close();
                Task<string> outTask = proc.StandardOutput.ReadToEndAsync(ct);
                Task<string> errTask = proc.StandardError.ReadToEndAsync(ct);
                await proc.WaitForExitAsync(ct).ConfigureAwait(false);

                return new InboxCliResult
                {
                    ExitCode = proc.ExitCode,
                    Output = StripAnsi(await outTask.ConfigureAwait(false)),
                    ErrorOutput = StripAnsi(await errTask.ConfigureAwait(false)),
                    CommandPreview = preview,
                };
            }
            catch (Exception ex)
            {
                return new InboxCliResult { ExitCode = -1, ErrorOutput = ex.Message, CommandPreview = preview };
            }
        }

        public static string BuildEncodedCommand(string scriptPath, IReadOnlyList<string> arguments)
        {
            var sb = new StringBuilder();
            sb.Append("[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); ");
            sb.Append("if (Get-Variable -Name PSStyle -ErrorAction Ignore) { $PSStyle.OutputRendering = 'PlainText' }; & ");
            sb.Append(QuotePsLiteral(scriptPath));
            if (arguments != null)
            {
                for (int i = 0; i < arguments.Count; i++)
                {
                    string arg = arguments[i] ?? string.Empty;
                    sb.Append(' ');
                    sb.Append(SwitchArgRegex.IsMatch(arg) ? arg : QuotePsLiteral(arg));
                }
            }
            sb.Append("; exit $LASTEXITCODE");
            return Convert.ToBase64String(Encoding.Unicode.GetBytes(sb.ToString()));
        }

        private static string QuotePsLiteral(string value)
        {
            return "'" + value.Replace("'", "''", StringComparison.Ordinal) + "'";
        }

        private static string StripAnsi(string? text)
        {
            if (string.IsNullOrEmpty(text) || text.IndexOf('\x1B') < 0) return text ?? string.Empty;
            return AnsiEscapeRegex.Replace(text, string.Empty);
        }

        private string ResolvePwshExe()
        {
            if (!string.IsNullOrWhiteSpace(_pwshExeOverride)) return _pwshExeOverride;
            string programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            string[] candidates =
            {
                Path.Combine(programFiles, "PowerShell", "7", "pwsh.exe"),
                Path.Combine(programFiles, "PowerShell", "7-preview", "pwsh.exe"),
            };
            foreach (string c in candidates)
            {
                if (File.Exists(c)) return c;
            }
            return "pwsh.exe";
        }
    }

    public sealed class InboxDecisionResult
    {
        public bool Success { get; init; }
        public string TicketRef { get; init; } = string.Empty;
        public string TargetStatus { get; init; } = string.Empty;
        public string Message { get; init; } = string.Empty;
        public InboxSpecWriteResult? SpecWrite { get; init; }
        public InboxCliResult? CliResult { get; init; }
        public bool ConflictDetected => SpecWrite?.Outcome == InboxSpecWriteOutcome.ConflictDetected;
    }

    public sealed class SharedQuestionDecisionResult
    {
        public string ShareKey { get; init; } = string.Empty;
        public IReadOnlyList<InboxDecisionResult> TicketResults { get; init; } = Array.Empty<InboxDecisionResult>();
        public bool AllSucceeded => TicketResults.Count > 0 && TicketResults.All(r => r.Success);
        public string Message => AllSucceeded
            ? $"Updated {TicketResults.Count} linked ticket(s)."
            : $"{TicketResults.Count(r => r.Success)} of {TicketResults.Count} linked ticket(s) updated. {TicketResults.FirstOrDefault(r => !r.Success)?.Message}".TrimEnd();
    }

    public sealed class ExternalRecheckTargetOutcome
    {
        public string Kind { get; init; } = string.Empty;
        public string Key { get; init; } = string.Empty;
        public string Ref { get; init; } = string.Empty;
        public string Outcome { get; init; } = string.Empty;
        public string State { get; init; } = string.Empty;
        public string Reason { get; init; } = string.Empty;
        public bool ActionRequired { get; init; }
        public bool Merged { get; init; }
    }

    public sealed class ExternalRecheckResult
    {
        public bool Success { get; init; }
        public string TicketRef { get; init; } = string.Empty;
        public string Action { get; init; } = string.Empty;
        public string TargetStatus { get; init; } = string.Empty;
        public string Reason { get; init; } = string.Empty;
        public IReadOnlyList<ExternalRecheckTargetOutcome> Targets { get; init; } = Array.Empty<ExternalRecheckTargetOutcome>();
        public InboxCliResult? CliResult { get; init; }
    }

    public sealed class InboxQuizDecisionService
    {
        private const RegexOptions Inv = RegexOptions.CultureInvariant | RegexOptions.Compiled;
        private const RegexOptions InvI = RegexOptions.CultureInvariant | RegexOptions.IgnoreCase | RegexOptions.Compiled;

        private static readonly Regex FenceLineRegex = new Regex(@"^\s*(`{3,}|~{3,})", Inv);
        private static readonly Regex AnyHeadingRegex = new Regex(@"^(#{1,6})\s+(.+?)\s*$", Inv);
        private static readonly Regex AuditHeadingRegex = new Regex(@"^##\s+(?:\d+(?:\.\d+)*\.?\s+)?Last Audit\b", InvI);
        private static readonly Regex PlanHeadingRegex = new Regex(@"\b(?:Phase\s+\d+|Tactical\s+Plan|Implementation\s+Plan|Plan)\b", InvI);
        private static readonly Regex PlanStepMarkerRegex = new Regex(@"^\s*(?:[-*+]\s+)?\*\*Status:\*\*\s*`\[(?<mark>[ x~])\]`", InvI);
        private static readonly Regex PlanCheckItemRegex = new Regex(@"^\s*(?:[-*+]|\d+\.)\s+\[(?<mark>[ xX~])\]\s+\S", Inv);
        private static readonly Regex OwnerInputsHeadingRegex = new Regex(@"^(#{2,4})\s+(?:\d+(?:\.\d+)*\.?\s+)?Owner inputs\b", InvI);
        private static readonly Regex OwnerBulletRegex = new Regex(@"^\s*-\s+\*\*(?<field>[^*:]+):\*\*\s*(?<value>.*)$", Inv);
        private static readonly Regex PlaceholderValueRegex = new Regex(@"^\[.*\]\s*$", Inv);
        private static readonly Regex SettledOwnerMarkRegex = new Regex(@" - (?:approved|done|dropped) \d{4}-\d{2}-\d{2}(?::.*)?$", Inv);

        private readonly string _harnessRoot;
        private readonly string _portfolioRoot;
        private readonly IInboxCliRunner _cliRunner;
        private readonly InboxQuizSpecWriter _specWriter;
        private readonly IPortfolioDataService? _portfolioDataService;
        private readonly Func<DateTimeOffset> _clock;

        public InboxQuizDecisionService(
            string harnessRoot,
            string portfolioRoot,
            IInboxCliRunner? cliRunner = null,
            InboxQuizSpecWriter? specWriter = null,
            IPortfolioDataService? portfolioDataService = null,
            Func<DateTimeOffset>? clock = null)
        {
            _harnessRoot = harnessRoot ?? string.Empty;
            _portfolioRoot = portfolioRoot ?? string.Empty;
            _clock = clock ?? (() => DateTimeOffset.Now);
            _cliRunner = cliRunner ?? new DefaultInboxCliRunner();
            _specWriter = specWriter ?? new InboxQuizSpecWriter(_clock);
            _portfolioDataService = portfolioDataService;
        }

        public InboxQuizSpecWriter SpecWriter => _specWriter;

        /// <summary>
        /// Infers restore status matching quiz-mode.md Step 6:
        /// In Progress (plan with progress) -> Tactical (plan without progress) ->
        /// Approved (approval ticket or complete settled owner inputs) -> Draft.
        /// Never returns Draft for an APPROVE: ticket.
        /// </summary>
        public static string InferRestoreStatus(string specPath, IReadOnlyList<string> specLines, bool wasApprovalTicket)
        {
            (bool hasPlan, bool hasProgress) = InspectPlanState(specPath, specLines);
            if (hasProgress) return "In Progress";
            if (hasPlan) return "Tactical";
            if (wasApprovalTicket) return "Approved";
            if (HasCompleteSettledOwnerInputs(specLines)) return "Approved";
            return "Draft";
        }

        public async Task<InboxDecisionResult> ApproveSpecAsync(
            SpecApprovalCardItem item,
            string? ownerWords = null,
            InboxSpecFingerprint? expectedFingerprint = null,
            string? repoRoot = null,
            CancellationToken ct = default)
        {
            if (item == null) return Fail(string.Empty, "Approval item is required.");
            string resolvedRoot = ResolveRepoRoot(item.Repo, item.SpecPath, repoRoot);
            (string statusNote, string updatedRaw) = ReadLedgerMeta(resolvedRoot, item.TicketId, item.StatusNote, FormatUtc(item.UpdatedAtUtc));

            InboxSpecWriteResult write = _specWriter.ApproveSpec(
                item.SpecPath, ownerWords, statusNote, updatedRaw, item.SummaryLine, expectedFingerprint);
            if (!write.Success) return FromWriteFailure(item.TicketRef, write);

            string[] updatedLines = ReadSharedLines(item.SpecPath);
            string targetStatus = write.AllItemsSettled
                ? InferRestoreStatus(item.SpecPath, updatedLines, wasApprovalTicket: true)
                : "BlockQuestions";
            string? nextNote = write.AllItemsSettled ? null : BuildNarrowedBlockNote(write.RemainingOpenNoteItems, statusNote);

            InboxCliResult cli = await RunUpdateStatusAsync(resolvedRoot, item.TicketId, targetStatus, "BlockQuestions", nextNote, ct).ConfigureAwait(false);
            return ToDecisionResult(item.TicketRef, targetStatus, write, cli);
        }

        public async Task<InboxDecisionResult> RequestSpecChangesAsync(
            SpecApprovalCardItem item,
            string feedbackText,
            string? updatedSummary = null,
            InboxSpecFingerprint? expectedFingerprint = null,
            string? repoRoot = null,
            CancellationToken ct = default)
        {
            if (item == null) return Fail(string.Empty, "Approval item is required.");
            string resolvedRoot = ResolveRepoRoot(item.Repo, item.SpecPath, repoRoot);
            (string statusNote, string updatedRaw) = ReadLedgerMeta(resolvedRoot, item.TicketId, item.StatusNote, FormatUtc(item.UpdatedAtUtc));

            InboxSpecWriteResult write = _specWriter.RequestSpecChanges(
                item.SpecPath, feedbackText, statusNote, updatedRaw, expectedFingerprint);
            if (!write.Success) return FromWriteFailure(item.TicketRef, write);

            string summary = InboxQuizSpecParser.FlattenText(updatedSummary);
            if (string.IsNullOrEmpty(summary)) summary = InboxQuizSpecParser.FlattenText(item.SummaryLine);
            if (string.IsNullOrEmpty(summary)) summary = InboxQuizSpecParser.ParseNoteApprovals(statusNote).FirstOrDefault() ?? "specification proposal";
            string nextNote = $"APPROVE: {summary}";

            // Zero Draft window: stays in BlockQuestions with updated APPROVE: note.
            InboxCliResult cli = await RunUpdateStatusAsync(resolvedRoot, item.TicketId, "BlockQuestions", "BlockQuestions", nextNote, ct).ConfigureAwait(false);
            return ToDecisionResult(item.TicketRef, "BlockQuestions", write, cli);
        }

        public async Task<InboxDecisionResult> RejectSpecAsync(
            SpecApprovalCardItem item,
            string reason,
            InboxSpecFingerprint? expectedFingerprint = null,
            string? repoRoot = null,
            CancellationToken ct = default)
        {
            if (item == null) return Fail(string.Empty, "Approval item is required.");
            string cleanReason = InboxQuizSpecParser.FlattenText(reason);
            InboxSpecWriteResult write = _specWriter.RejectSpec(item.SpecPath, cleanReason, item.SummaryLine, expectedFingerprint);
            if (!write.Success) return FromWriteFailure(item.TicketRef, write);

            string resolvedRoot = ResolveRepoRoot(item.Repo, item.SpecPath, repoRoot);
            string archiveNote = $"not needed: {cleanReason}";
            InboxCliResult cli = await RunUpdateStatusAsync(resolvedRoot, item.TicketId, "Archived", "BlockQuestions", archiveNote, ct).ConfigureAwait(false);
            return ToDecisionResult(item.TicketRef, "Archived", write, cli);
        }

        public async Task<InboxDecisionResult> AnswerQuestionAsync(
            QuizQuestionItem item,
            string answerText,
            string? reason = null,
            string? statusNote = null,
            string? updatedRaw = null,
            IEnumerable<string>? idPrefixes = null,
            InboxSpecFingerprint? expectedFingerprint = null,
            string? repoRoot = null,
            CancellationToken ct = default)
        {
            if (item == null) return Fail(string.Empty, "Question item is required.");
            string resolvedRoot = ResolveRepoRoot(item.Repo, item.SpecPath, repoRoot);
            (string resolvedNote, string resolvedUpdated) = ReadLedgerMeta(resolvedRoot, item.TicketId, statusNote, updatedRaw ?? FormatUtc(item.UpdatedAtUtc));

            InboxSpecWriteResult write = _specWriter.RecordQuestionAnswer(
                item.SpecPath, item.QuestionText, answerText, reason, resolvedNote, resolvedUpdated, idPrefixes, expectedFingerprint);
            if (!write.Success) return FromWriteFailure(item.TicketRef, write);

            string[] updatedLines = ReadSharedLines(item.SpecPath);
            bool wasApproval = InboxQuizSpecParser.ParseNoteApprovals(resolvedNote).Count > 0;
            string targetStatus = write.AllItemsSettled
                ? InferRestoreStatus(item.SpecPath, updatedLines, wasApproval)
                : "BlockQuestions";
            string? nextNote = write.AllItemsSettled ? null : BuildNarrowedBlockNote(write.RemainingOpenNoteItems, resolvedNote);

            InboxCliResult cli = await RunUpdateStatusAsync(resolvedRoot, item.TicketId, targetStatus, "BlockQuestions", nextNote, ct).ConfigureAwait(false);
            return ToDecisionResult(item.TicketRef, targetStatus, write, cli);
        }

        public async Task<SharedQuestionDecisionResult> AnswerSharedQuestionGroupAsync(
            SharedQuizQuestionGroup group,
            string answerText,
            string? reason = null,
            IReadOnlyDictionary<string, InboxSpecFingerprint>? expectedFingerprints = null,
            IReadOnlyDictionary<string, string>? statusNotesByTicketRef = null,
            IReadOnlyDictionary<string, string>? updatedRawByTicketRef = null,
            IEnumerable<string>? idPrefixes = null,
            CancellationToken ct = default)
        {
            if (group == null || group.Items.Count == 0)
            {
                return new SharedQuestionDecisionResult { ShareKey = group?.ShareKey ?? string.Empty };
            }

            string[] prefixes = idPrefixes?.ToArray() ?? Array.Empty<string>();
            var results = new List<InboxDecisionResult>(group.Items.Count);
            foreach (QuizQuestionItem item in group.Items)
            {
                InboxSpecFingerprint? fp = null;
                expectedFingerprints?.TryGetValue(item.TicketRef, out fp);
                string? note = null;
                statusNotesByTicketRef?.TryGetValue(item.TicketRef, out note);
                string? updated = null;
                updatedRawByTicketRef?.TryGetValue(item.TicketRef, out updated);

                InboxDecisionResult res = await AnswerQuestionAsync(
                    item, answerText, reason, note, updated, prefixes, fp, repoRoot: null, ct).ConfigureAwait(false);
                results.Add(res);
            }

            return new SharedQuestionDecisionResult
            {
                ShareKey = group.ShareKey,
                TicketResults = results,
            };
        }

        public async Task<InboxDecisionResult> CompleteOwnerActionAsync(
            OwnerActionItem item,
            string observedResult,
            string? actionText = null,
            IEnumerable<string>? idPrefixes = null,
            InboxSpecFingerprint? expectedFingerprint = null,
            string? repoRoot = null,
            CancellationToken ct = default)
        {
            if (item == null) return Fail(string.Empty, "Owner action item is required.");
            string resolvedRoot = ResolveRepoRoot(item.Repo, item.SpecPath, repoRoot);
            (string resolvedNote, string resolvedUpdated) = ReadLedgerMeta(resolvedRoot, item.TicketId, item.StatusNote, FormatUtc(item.UpdatedAtUtc));
            string chosenAction = !string.IsNullOrWhiteSpace(actionText) ? actionText : item.PrimaryActionText;

            InboxSpecWriteResult write = _specWriter.RecordOwnerActionDone(
                item.SpecPath, chosenAction, observedResult, resolvedNote, resolvedUpdated, idPrefixes, expectedFingerprint);
            if (!write.Success) return FromWriteFailure(item.TicketRef, write);

            string expectedStatus = string.IsNullOrWhiteSpace(item.Status) ? "BlockQuestions" : item.Status;
            string[] updatedLines = ReadSharedLines(item.SpecPath);
            bool wasApproval = InboxQuizSpecParser.ParseNoteApprovals(resolvedNote).Count > 0;
            string targetStatus = write.AllItemsSettled
                ? InferRestoreStatus(item.SpecPath, updatedLines, wasApproval)
                : expectedStatus;
            string? nextNote = write.AllItemsSettled ? null : BuildNarrowedBlockNote(write.RemainingOpenNoteItems, resolvedNote);

            InboxCliResult cli = await RunUpdateStatusAsync(resolvedRoot, item.TicketId, targetStatus, expectedStatus, nextNote, ct).ConfigureAwait(false);
            return ToDecisionResult(item.TicketRef, targetStatus, write, cli);
        }

        public Task<InboxDecisionResult> DeferOwnerActionAsync(OwnerActionItem item, CancellationToken ct = default)
        {
            if (item == null) return Task.FromResult(Fail(string.Empty, "Owner action item is required."));
            return DeferOwnerActionAsync(item.TicketRef, ct);
        }

        public async Task<InboxDecisionResult> DeferOwnerActionAsync(string targetOrSittingKey, CancellationToken ct = default)
        {
            if (string.IsNullOrWhiteSpace(targetOrSittingKey))
            {
                return Fail(string.Empty, "Target ticket ref or sitting key is required.");
            }

            string clean = targetOrSittingKey.Trim();
            string scriptPath = Path.Combine(_harnessRoot, "portfolio", "owner-acts.ps1");
            InboxCliResult cli = await _cliRunner.RunAsync(new InboxCliRequest
            {
                ScriptPath = scriptPath,
                Arguments = new[] { "-Defer", clean },
                PortfolioRoot = _portfolioRoot,
            }, ct).ConfigureAwait(false);

            return new InboxDecisionResult
            {
                Success = cli.Success,
                TicketRef = clean,
                TargetStatus = string.Empty,
                Message = cli.Success ? $"Deferred '{clean}'." : $"Defer failed (exit {cli.ExitCode}): {cli.Message}",
                CliResult = cli,
            };
        }

        public async Task<InboxDecisionResult> RecordManualTestPassAsync(
            ManualDeviceTestItem item,
            string? notes = null,
            IReadOnlyList<string>? attachmentSourcePaths = null,
            byte[]? clipboardPngBytes = null,
            InboxSpecFingerprint? expectedFingerprint = null,
            string? repoRoot = null,
            CancellationToken ct = default)
        {
            if (item == null) return Fail(string.Empty, "Manual test item is required.");
            InboxSpecWriteResult write = _specWriter.RecordManualTestResult(
                item.SpecPath, passed: true, notes, attachmentSourcePaths, clipboardPngBytes, clipboardFileName: null, expectedFingerprint);
            if (!write.Success) return FromWriteFailure(item.TicketRef, write);

            string resolvedRoot = ResolveRepoRoot(item.Repo, item.SpecPath, repoRoot);
            string targetStatus = write.HasCleanAuditForVerified && !write.HasOpenReleaseItems ? "Verified" : "Implemented";
            InboxCliResult cli = await RunUpdateStatusAsync(resolvedRoot, item.TicketId, targetStatus, "BlockNeedUserTest", statusNote: null, ct).ConfigureAwait(false);
            return ToDecisionResult(item.TicketRef, targetStatus, write, cli);
        }

        public async Task<InboxDecisionResult> RecordManualTestFailAsync(
            ManualDeviceTestItem item,
            string failureNotes,
            IReadOnlyList<string>? attachmentSourcePaths = null,
            byte[]? clipboardPngBytes = null,
            InboxSpecFingerprint? expectedFingerprint = null,
            string? repoRoot = null,
            CancellationToken ct = default)
        {
            if (item == null) return Fail(string.Empty, "Manual test item is required.");
            string cleanNotes = InboxQuizSpecParser.FlattenText(failureNotes);
            InboxSpecWriteResult write = _specWriter.RecordManualTestResult(
                item.SpecPath, passed: false, cleanNotes, attachmentSourcePaths, clipboardPngBytes, clipboardFileName: null, expectedFingerprint);
            if (!write.Success) return FromWriteFailure(item.TicketRef, write);

            string resolvedRoot = ResolveRepoRoot(item.Repo, item.SpecPath, repoRoot);
            string today = _clock().ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            string note = $"Manual test failed ({today}): {cleanNotes}";
            if (note.Length > 240) note = note.Substring(0, 237).TrimEnd() + "..";

            InboxCliResult cli = await RunUpdateStatusAsync(resolvedRoot, item.TicketId, "Partial", "BlockNeedUserTest", note, ct).ConfigureAwait(false);
            return ToDecisionResult(item.TicketRef, "Partial", write, cli);
        }

        public Task<ExternalRecheckResult> RecheckExternalWaitAsync(ExternalWaitItem item, string? repoRoot = null, CancellationToken ct = default)
        {
            if (item == null)
            {
                return Task.FromResult(new ExternalRecheckResult { Success = false, Reason = "External wait item is required." });
            }
            return RecheckExternalWaitAsync(item.Repo, item.TicketId, item.SpecPath, repoRoot, ct);
        }

        public async Task<ExternalRecheckResult> RecheckExternalWaitAsync(
            string repoKey,
            string ticketId,
            string? specPath = null,
            string? repoRoot = null,
            CancellationToken ct = default)
        {
            string ticketRef = string.IsNullOrWhiteSpace(repoKey) ? ticketId : $"{repoKey}:{ticketId}";
            if (string.IsNullOrWhiteSpace(ticketId))
            {
                return new ExternalRecheckResult { Success = false, TicketRef = ticketRef, Reason = "Ticket id is required." };
            }

            string resolvedRoot = ResolveRepoRoot(repoKey, specPath, repoRoot);
            string scriptPath = Path.Combine(_harnessRoot, "spec_catalog", "check-external-blocks.ps1");
            InboxCliResult cli = await _cliRunner.RunAsync(new InboxCliRequest
            {
                ScriptPath = scriptPath,
                Arguments = new[] { "-Id", ticketId.Trim(), "-Json" },
                ProjectRoot = resolvedRoot,
                PortfolioRoot = _portfolioRoot,
            }, ct).ConfigureAwait(false);

            return ParseExternalRecheckOutput(ticketRef, cli);
        }

        public Task<InboxDecisionResult> ResumeStalledTicketAsync(StalledTicketItem item, CancellationToken ct = default)
        {
            if (item == null) return Task.FromResult(Fail(string.Empty, "Stalled ticket item is required."));
            return ResumeStalledTicketAsync(item.TicketRef, ct);
        }

        public async Task<InboxDecisionResult> ResumeStalledTicketAsync(string ticketRef, CancellationToken ct = default)
        {
            if (string.IsNullOrWhiteSpace(ticketRef))
            {
                return Fail(string.Empty, "Ticket reference ('repo:id') is required.");
            }

            string clean = ticketRef.Trim();
            if (_portfolioDataService != null)
            {
                PortfolioCliResult dsRes = await _portfolioDataService.HoldTargetAsync(clean, hold: false, ct).ConfigureAwait(false);
                var mapped = new InboxCliResult
                {
                    ExitCode = dsRes.ExitCode,
                    Output = dsRes.Output,
                    ErrorOutput = dsRes.ErrorOutput,
                    CommandPreview = dsRes.CommandPreview,
                };
                return new InboxDecisionResult
                {
                    Success = dsRes.Success,
                    TicketRef = clean,
                    Message = dsRes.Success ? $"Resumed '{clean}'." : $"Resume failed (exit {dsRes.ExitCode}): {dsRes.Message}",
                    CliResult = mapped,
                };
            }

            string pqScript = Path.Combine(_harnessRoot, "portfolio", "pq.ps1");
            InboxCliResult cli = await _cliRunner.RunAsync(new InboxCliRequest
            {
                ScriptPath = pqScript,
                Arguments = new[] { "release", clean },
                PortfolioRoot = _portfolioRoot,
            }, ct).ConfigureAwait(false);

            return new InboxDecisionResult
            {
                Success = cli.Success,
                TicketRef = clean,
                Message = cli.Success ? $"Resumed '{clean}'." : $"Resume failed (exit {cli.ExitCode}): {cli.Message}",
                CliResult = cli,
            };
        }

        private Task<InboxCliResult> RunUpdateStatusAsync(
            string repoRoot,
            string ticketId,
            string targetStatus,
            string expectedStatus,
            string? statusNote,
            CancellationToken ct)
        {
            var args = new List<string>
            {
                "-Id", ticketId,
                "-Status", targetStatus,
                "-ExpectedStatus", expectedStatus,
            };
            if (statusNote != null)
            {
                args.Add("-StatusNote");
                args.Add(statusNote);
            }

            string scriptPath = Path.Combine(_harnessRoot, "spec_catalog", "update.ps1");
            return _cliRunner.RunAsync(new InboxCliRequest
            {
                ScriptPath = scriptPath,
                Arguments = args,
                ProjectRoot = repoRoot,
                PortfolioRoot = _portfolioRoot,
            }, ct);
        }

        private static InboxDecisionResult FromWriteFailure(string ticketRef, InboxSpecWriteResult write)
        {
            return new InboxDecisionResult
            {
                Success = false,
                TicketRef = ticketRef,
                Message = write.Message,
                SpecWrite = write,
            };
        }

        private static InboxDecisionResult ToDecisionResult(string ticketRef, string targetStatus, InboxSpecWriteResult write, InboxCliResult cli)
        {
            return new InboxDecisionResult
            {
                Success = cli.Success,
                TicketRef = ticketRef,
                TargetStatus = targetStatus,
                Message = cli.Success ? $"{write.Message} Status -> {targetStatus}." : $"Spec updated, but update.ps1 failed (exit {cli.ExitCode}): {cli.Message}",
                SpecWrite = write,
                CliResult = cli,
            };
        }

        private static InboxDecisionResult Fail(string ticketRef, string message)
        {
            return new InboxDecisionResult { Success = false, TicketRef = ticketRef, Message = message };
        }

        private static ExternalRecheckResult ParseExternalRecheckOutput(string ticketRef, InboxCliResult cli)
        {
            string raw = (cli.Output ?? string.Empty).Trim();
            if (!cli.Success && string.IsNullOrWhiteSpace(raw))
            {
                return new ExternalRecheckResult { Success = false, TicketRef = ticketRef, Reason = cli.Message, CliResult = cli };
            }

            try
            {
                int jsonStart = raw.IndexOf('[');
                int objStart = raw.IndexOf('{');
                string jsonSlice = raw;
                if (jsonStart >= 0 && (objStart < 0 || jsonStart < objStart)) jsonSlice = raw.Substring(jsonStart);
                else if (objStart >= 0) jsonSlice = raw.Substring(objStart);

                using JsonDocument doc = JsonDocument.Parse(jsonSlice);
                JsonElement entry = doc.RootElement.ValueKind == JsonValueKind.Array && doc.RootElement.GetArrayLength() > 0
                    ? doc.RootElement[0]
                    : doc.RootElement;

                if (entry.ValueKind != JsonValueKind.Object)
                {
                    return new ExternalRecheckResult { Success = cli.Success, TicketRef = ticketRef, Action = "none", Reason = "No target output returned.", CliResult = cli };
                }

                var targets = new List<ExternalRecheckTargetOutcome>();
                if (entry.TryGetProperty("targets", out JsonElement tArr) && tArr.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement t in tArr.EnumerateArray())
                    {
                        if (t.ValueKind != JsonValueKind.Object) continue;
                        targets.Add(new ExternalRecheckTargetOutcome
                        {
                            Kind = GetJsonString(t, "kind"),
                            Key = GetJsonString(t, "key"),
                            Ref = GetJsonString(t, "ref"),
                            Outcome = GetJsonString(t, "outcome"),
                            State = GetJsonString(t, "state"),
                            Reason = GetJsonString(t, "reason"),
                            ActionRequired = GetJsonBool(t, "actionRequired"),
                            Merged = GetJsonBool(t, "merged"),
                        });
                    }
                }

                return new ExternalRecheckResult
                {
                    Success = cli.Success,
                    TicketRef = ticketRef,
                    Action = GetJsonString(entry, "action"),
                    TargetStatus = GetJsonString(entry, "targetStatus"),
                    Reason = GetJsonString(entry, "reason"),
                    Targets = targets,
                    CliResult = cli,
                };
            }
            catch (JsonException ex)
            {
                return new ExternalRecheckResult { Success = false, TicketRef = ticketRef, Reason = $"Unreadable JSON from check-external-blocks.ps1: {ex.Message}", CliResult = cli };
            }
        }

        private string ResolveRepoRoot(string repoKey, string? specPath, string? explicitRepoRoot)
        {
            if (!string.IsNullOrWhiteSpace(explicitRepoRoot)) return Path.GetFullPath(explicitRepoRoot);

            if (!string.IsNullOrWhiteSpace(_portfolioRoot) && !string.IsNullOrWhiteSpace(repoKey))
            {
                string reposJson = Path.Combine(_portfolioRoot, "repos.json");
                if (File.Exists(reposJson))
                {
                    try
                    {
                        using JsonDocument doc = JsonDocument.Parse(ReadSharedText(reposJson));
                        if (doc.RootElement.TryGetProperty("repos", out JsonElement arr) && arr.ValueKind == JsonValueKind.Array)
                        {
                            foreach (JsonElement r in arr.EnumerateArray())
                            {
                                if (string.Equals(GetJsonString(r, "key"), repoKey.Trim(), StringComparison.OrdinalIgnoreCase))
                                {
                                    string p = GetJsonString(r, "path");
                                    if (!string.IsNullOrWhiteSpace(p)) return Path.GetFullPath(p);
                                }
                            }
                        }
                    }
                    catch { }
                }
            }

            if (!string.IsNullOrWhiteSpace(specPath))
            {
                DirectoryInfo? dir = new DirectoryInfo(Path.GetDirectoryName(Path.GetFullPath(specPath)) ?? string.Empty);
                for (int i = 0; i < 6 && dir != null; i++)
                {
                    if (File.Exists(Path.Combine(dir.FullName, ".sza-profile.json"))
                        || File.Exists(Path.Combine(dir.FullName, "PLAN", "spec-catalog.jsonl")))
                    {
                        return dir.FullName;
                    }
                    dir = dir.Parent;
                }
            }

            return string.Empty;
        }

        private static (string StatusNote, string UpdatedRaw) ReadLedgerMeta(string repoRoot, string ticketId, string? fallbackNote, string? fallbackUpdated)
        {
            string note = fallbackNote ?? string.Empty;
            string updated = fallbackUpdated ?? string.Empty;
            if (string.IsNullOrWhiteSpace(repoRoot) || string.IsNullOrWhiteSpace(ticketId)) return (note, updated);

            string journal = Path.Combine(repoRoot, "PLAN", "spec-catalog.jsonl");
            if (!File.Exists(journal)) return (note, updated);

            try
            {
                foreach (string line in ReadSharedText(journal).Split('\n', StringSplitOptions.RemoveEmptyEntries))
                {
                    string trim = line.Trim();
                    if (trim.Length == 0) continue;
                    using JsonDocument doc = JsonDocument.Parse(trim);
                    JsonElement el = doc.RootElement;
                    if (!string.Equals(GetJsonString(el, "id"), ticketId.Trim(), StringComparison.OrdinalIgnoreCase)) continue;
                    if (string.IsNullOrEmpty(note)) note = GetJsonString(el, "statusNote");
                    if (string.IsNullOrEmpty(updated)) updated = GetJsonString(el, "updated");
                    break;
                }
            }
            catch { }

            return (note, updated);
        }

        private static (bool HasPlan, bool HasProgress) InspectPlanState(string specPath, IReadOnlyList<string> specLines)
        {
            bool hasPlan = false;
            bool hasProgress = false;

            if (!string.IsNullOrWhiteSpace(specPath))
            {
                string fullSpec = Path.GetFullPath(specPath);
                string parent = Path.GetDirectoryName(fullSpec) ?? string.Empty;
                string folder = Path.Combine(parent, Path.GetFileNameWithoutExtension(fullSpec));
                if (Directory.Exists(folder))
                {
                    try
                    {
                        foreach (string file in PqFileEngineBridge.ListFiles(folder, "*.md"))
                        {
                            string name = Path.GetFileName(file);
                            if (!name.StartsWith("PHASE_", StringComparison.OrdinalIgnoreCase)
                                && !string.Equals(name, "INDEX.md", StringComparison.OrdinalIgnoreCase)) continue;
                            string text = ReadSharedText(file);
                            if (string.IsNullOrWhiteSpace(text)) continue;
                            hasPlan = true;
                            if (HasTickedProgress(text.Replace("\r\n", "\n", StringComparison.Ordinal).Split('\n')))
                            {
                                hasProgress = true;
                                return (true, true);
                            }
                        }
                    }
                    catch { }
                }
            }

            if (specLines != null && specLines.Count > 0)
            {
                bool inFence = false;
                string fenceMarker = string.Empty;
                bool inAudit = false;
                int auditLevel = 0;
                bool inPlanSection = false;
                int planLevel = 0;

                for (int i = 0; i < specLines.Count; i++)
                {
                    string line = specLines[i] ?? string.Empty;
                    Match fm = FenceLineRegex.Match(line);
                    if (fm.Success)
                    {
                        string marker = fm.Groups[1].Value;
                        if (!inFence) { inFence = true; fenceMarker = marker; }
                        else if (marker[0] == fenceMarker[0] && marker.Length >= fenceMarker.Length) { inFence = false; fenceMarker = string.Empty; }
                        continue;
                    }
                    if (inFence) continue;

                    Match hm = AnyHeadingRegex.Match(line);
                    if (hm.Success)
                    {
                        int level = hm.Groups[1].Value.Length;
                        string heading = hm.Groups[2].Value;
                        if (inAudit && level <= auditLevel) { inAudit = false; auditLevel = 0; }
                        if (inPlanSection && level <= planLevel) { inPlanSection = false; planLevel = 0; }
                        if (!inAudit && level >= 2 && AuditHeadingRegex.IsMatch(line)) { inAudit = true; auditLevel = level; continue; }
                        if (!inAudit && level >= 2 && PlanHeadingRegex.IsMatch(heading)) { inPlanSection = true; planLevel = level; continue; }
                        continue;
                    }
                    if (inAudit) continue;

                    Match sm = PlanStepMarkerRegex.Match(line);
                    if (sm.Success)
                    {
                        hasPlan = true;
                        string mark = sm.Groups["mark"].Value;
                        if (mark == "x" || mark == "~") { hasProgress = true; break; }
                    }
                    else if (inPlanSection)
                    {
                        if (!string.IsNullOrWhiteSpace(line) && !Regex.IsMatch(line.Trim(), @"^([-*_])\1{2,}$")) hasPlan = true;
                        Match cm = PlanCheckItemRegex.Match(line);
                        if (cm.Success)
                        {
                            string mark = cm.Groups["mark"].Value;
                            if (mark == "x" || mark == "X" || mark == "~") { hasProgress = true; break; }
                        }
                    }
                }
            }

            return (hasPlan, hasProgress);
        }

        private static bool HasTickedProgress(IReadOnlyList<string> lines)
        {
            for (int i = 0; i < lines.Count; i++)
            {
                string line = lines[i];
                Match sm = PlanStepMarkerRegex.Match(line);
                if (sm.Success)
                {
                    string mark = sm.Groups["mark"].Value;
                    if (mark == "x" || mark == "~") return true;
                }
                Match cm = PlanCheckItemRegex.Match(line);
                if (cm.Success)
                {
                    string mark = cm.Groups["mark"].Value;
                    if (mark == "x" || mark == "X" || mark == "~") return true;
                }
            }
            return false;
        }

        private static bool HasCompleteSettledOwnerInputs(IReadOnlyList<string> specLines)
        {
            if (specLines == null || specLines.Count == 0) return false;
            int start = -1;
            int level = 0;
            for (int i = 0; i < specLines.Count; i++)
            {
                Match hm = OwnerInputsHeadingRegex.Match(specLines[i] ?? string.Empty);
                if (hm.Success) { start = i; level = hm.Groups[1].Value.Length; break; }
            }
            if (start < 0) return false;

            int end = specLines.Count;
            for (int i = start + 1; i < specLines.Count; i++)
            {
                Match h = AnyHeadingRegex.Match(specLines[i] ?? string.Empty);
                if (h.Success && h.Groups[1].Value.Length <= level) { end = i; break; }
            }

            bool hasRelated = false;
            bool hasSettledOrExtra = false;
            for (int i = start + 1; i < end; i++)
            {
                Match bm = OwnerBulletRegex.Match(specLines[i] ?? string.Empty);
                if (!bm.Success) continue;
                string field = bm.Groups["field"].Value.Trim();
                string value = bm.Groups["value"].Value.Trim();
                if (string.IsNullOrWhiteSpace(value) || PlaceholderValueRegex.IsMatch(value)) return false;

                if (string.Equals(field, "Related tickets", StringComparison.OrdinalIgnoreCase))
                {
                    hasRelated = true;
                }
                else
                {
                    if (string.Equals(field, "APPROVE", StringComparison.Ordinal) || string.Equals(field, "DO", StringComparison.Ordinal))
                    {
                        if (!SettledOwnerMarkRegex.IsMatch(value)) return false;
                    }
                    hasSettledOrExtra = true;
                }
            }
            return hasRelated && hasSettledOrExtra;
        }

        private static string BuildNarrowedBlockNote(IReadOnlyList<string> remainingOpenItems, string fallbackNote)
        {
            if (remainingOpenItems == null || remainingOpenItems.Count == 0) return fallbackNote;
            return string.Join("; ", remainingOpenItems);
        }

        private static string FormatUtc(DateTimeOffset? value)
        {
            return value.HasValue ? value.Value.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture) : string.Empty;
        }

        private static string ReadSharedText(string path)
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var sr = new StreamReader(fs, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
            return sr.ReadToEnd();
        }

        private static string[] ReadSharedLines(string path)
        {
            if (string.IsNullOrWhiteSpace(path) || !File.Exists(path)) return Array.Empty<string>();
            try
            {
                return ReadSharedText(path).Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n').Split('\n');
            }
            catch
            {
                return Array.Empty<string>();
            }
        }

        private static string GetJsonString(JsonElement el, string prop)
        {
            if (el.ValueKind != JsonValueKind.Object || !el.TryGetProperty(prop, out JsonElement v)) return string.Empty;
            return v.ValueKind == JsonValueKind.String ? (v.GetString() ?? string.Empty) : string.Empty;
        }

        private static bool GetJsonBool(JsonElement el, string prop)
        {
            return el.ValueKind == JsonValueKind.Object
                && el.TryGetProperty(prop, out JsonElement v)
                && v.ValueKind == JsonValueKind.True;
        }
    }
}
