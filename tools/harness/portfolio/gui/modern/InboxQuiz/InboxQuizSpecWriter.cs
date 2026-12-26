#nullable enable
// CANONR-1032 (child 2/6 of CANONR-0937): atomic BOM/EOL-preserving spec write-back engine
// matching TASK-FLOW, quiz-mode.md, _quiz-questions.ps1, attachment-capture.ps1, and _audit-evidence.ps1.
// Zero WPF, zero WinForms, zero network, zero batch-approval APIs, never mutates **Status:**.
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace PQShell.Modern.InboxQuiz
{
    public enum InboxLineEndingStyle { Lf = 0, CrLf = 1, Mixed = 2 }
    public enum InboxSpecWriteOutcome { Written = 0, ConflictDetected = 1, ValidationFailed = 2, SafetyViolation = 3, Failed = 4 }

    public sealed class InboxSpecFingerprint
    {
        public string FilePath { get; init; } = string.Empty;
        public bool HasUtf8Bom { get; init; }
        public InboxLineEndingStyle LineEndingStyle { get; init; } = InboxLineEndingStyle.Lf;
        public long ByteLength { get; init; }
        public DateTime LastWriteTimeUtc { get; init; }
        public string Sha256Hex { get; init; } = string.Empty;

        public bool Matches(InboxSpecFingerprint? other) =>
            other != null && ByteLength == other.ByteLength && LastWriteTimeUtc == other.LastWriteTimeUtc
            && string.Equals(Sha256Hex, other.Sha256Hex, StringComparison.OrdinalIgnoreCase);
    }

    public sealed class InboxSpecWriteResult
    {
        public InboxSpecWriteOutcome Outcome { get; init; }
        public bool Success => Outcome == InboxSpecWriteOutcome.Written;
        public string Message { get; init; } = string.Empty;
        public string SpecPath { get; init; } = string.Empty;
        public InboxSpecFingerprint? UpdatedFingerprint { get; init; }
        public bool AllItemsSettled { get; init; }
        public IReadOnlyList<string> RemainingOpenNoteItems { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> CopiedAttachmentPaths { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> AttachmentMarkdownLinks { get; init; } = Array.Empty<string>();
        public string EvidenceLogPath { get; init; } = string.Empty;
        public bool HasOpenReleaseItems { get; init; }
        public bool HasCleanAuditForVerified { get; init; }
    }

    public sealed class InboxQuizSpecWriter
    {
        private const int MaxUniqueAttachmentAttempts = 9999;
        private const int ReplaceTimeoutMs = 3000;
        private const RegexOptions Inv = RegexOptions.CultureInvariant | RegexOptions.Compiled;
        private const RegexOptions InvI = RegexOptions.CultureInvariant | RegexOptions.IgnoreCase | RegexOptions.Compiled;

        private static readonly byte[] PngSignature = { 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A };
        private static readonly Regex FenceLineRegex = new Regex(@"^\s*(`{3,}|~{3,})", Inv);
        private static readonly Regex StatusHeaderRegex = new Regex(@"^\*\*Status:\*\*\s*(?<val>.*?)\s*$", Inv);
        private static readonly Regex AnyHeadingRegex = new Regex(@"^(#{1,6})\s+(.*)$", Inv);
        private static readonly Regex OwnerInputsHeadingRegex = new Regex(@"^(#{2,4})\s+(?:\d+(?:\.\d+)*\.?\s+)?Owner inputs\b", InvI);
        private static readonly Regex QuestionHeadingRegex = new Regex(@"^### Questions \((v\d+), (\d{4}-\d{2}-\d{2})\)(.*)$", Inv);
        private static readonly Regex QuestionAnsweredSuffixRegex = new Regex(@"^\s+- answered (\d{4}-\d{2}-\d{2})\s*$", Inv);
        private static readonly Regex DecisionHeadingRegex = new Regex(@"^### Quiz decisions \((\d{4}-\d{2}-\d{2})(?:[^)]*)\)\s*$", Inv);
        private static readonly Regex OwnerApproveLineRegex = new Regex(@"^(\s*-\s+\*\*APPROVE:\*\*\s*)(.*?)\s*$", Inv);
        private static readonly Regex OwnerApprovedMarkRegex = new Regex(@"^(.*?) - approved (\d{4}-\d{2}-\d{2})(?::(.*))?$", Inv);
        private static readonly Regex OwnerDoLineRegex = new Regex(@"^(\s*-\s+\*\*DO:\*\*\s*)(.*?)\s*$", Inv);
        private static readonly Regex OwnerDoMarkRegex = new Regex(@"^(.*?) - (?:done|dropped) (\d{4}-\d{2}-\d{2})(?::(.*))?$", Inv);
        private static readonly Regex AuditHeadingRegex = new Regex(@"^##\s+(?:\d+(?:\.\d+)*\.?\s+)?Last Audit\b", InvI);
        private static readonly Regex AuditDateLineRegex = new Regex(@"^\*\*Date:\*\*.*$", InvI);
        private static readonly Regex AuditCountsLineRegex = new Regex(@"^\s*(?:\*\*)?Counts:(?:\*\*)?.*$", Inv);
        private static readonly Regex AuditManualCountRegex = new Regex(@"\bMANUAL\s+(\d+)\b", Inv);
        private static readonly Regex AuditPassCountRegex = new Regex(@"\bPASS\s+(\d+)\b", Inv);
        private static readonly Regex AuditWarnCountRegex = new Regex(@"\bWARN\s+(\d+)\b", Inv);
        private static readonly Regex AuditFailCountRegex = new Regex(@"\bFAIL\s+(\d+)\b", Inv);
        private static readonly Regex AuditReleaseCountRegex = new Regex(@"\bRELEASE\s+(\d+)\b", Inv);
        private static readonly Regex AuditReleaseItemRegex = new Regex(@"^\s*(?:(?:\d+\.|[-*+])\s+)?(?:\[[ xX]\]\s*)?(?:\*\*)?RELEASE(?![\w-])(?!(?i:\s*(?:\*\*)?\s*[:-]\s*(?:\*\*)?\s*(?:none|0)\s*\.?\s*$))", Inv);
        private static readonly Regex ExecutedCheckRegex = new Regex(@"(?i)^(?!\s*(?:(?:\d+\.|[-*+])\s+)?\[ \])[^`]*`([^`]+)`.*?\bexit(?:\s+code)?\s*[:=]?\s*0\b", Inv);
        private static readonly Regex BareExistenceHeadRegex = new Regex(@"(?i)^(?:(?:!|-not)\s+)?(?:Test-Path|Get-Item|gi|Get-ChildItem|gci|ls|dir|stat)\b|^(?:test\s+-[efdsrwLx]\b|\[\s+-[efdsrwLx]\b.*\]|if\s+(?:not\s+)?exist\b)", Inv);
        private static readonly Regex TrivialPipeSinkRegex = new Regex(@"(?i)^\s*(?:Out-Null|Out-String|Format-Table|ft|Format-List|fl|Write-Host|Write-Output)\b", Inv);
        private static readonly Regex EvidenceLinkLineRegex = new Regex(@"^\s*Evidence:\s*\[", Inv);
        private static readonly Regex DoPrefixStripRegex = new Regex(@"^(?:\*\*)?DO:(?:\*\*)?\s*", Inv);
        private static readonly Regex QPrefixStripRegex = new Regex(@"^(?:\*\*)?Q:(?:\*\*)?\s*", Inv);
        private static readonly Regex Section10OrLaterRegex = new Regex(@"^##\s+(?:10\.|Blocked tickets\b|Last Audit\b|Release note\b)", InvI);
        private static readonly Regex SubHeadingChecksRegex = new Regex(@"^###\s+Checks run\b", InvI);
        private static readonly Regex SubHeadingManualRegex = new Regex(@"^###\s+Manual\s*/\s*on-target\b", InvI);
        private static readonly Regex BlockQItemRegex = new Regex(@"^-\s+Q:\s*(.+?)\s*$", Inv);
        private static readonly Regex InvalidApproveMarkRegex = new Regex(@" - (?:done|dropped) \d{4}-\d{2}-\d{2}(?::.*)?$", Inv);

        private readonly Func<DateTimeOffset> _clock;
        public InboxQuizSpecWriter(Func<DateTimeOffset>? clock = null) { _clock = clock ?? (() => DateTimeOffset.Now); }

        public static InboxSpecFingerprint CaptureFingerprint(string specPath) => ReadSpecAndFingerprint(specPath).Fingerprint;

        public static (string RawText, InboxSpecFingerprint Fingerprint) ReadSpecAndFingerprint(string specPath)
        {
            if (string.IsNullOrWhiteSpace(specPath)) throw new ArgumentException("Spec path is required.", nameof(specPath));
            string fullPath = Path.GetFullPath(specPath);
            byte[] bytes = ReadAllBytesShared(fullPath);
            bool hasBom = bytes.Length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF;
            int off = hasBom ? 3 : 0;
            string rawText = new UTF8Encoding(false, false).GetString(bytes, off, bytes.Length - off);
            return (rawText, new InboxSpecFingerprint
            {
                FilePath = fullPath, HasUtf8Bom = hasBom, LineEndingStyle = DetectLineEndingStyle(rawText),
                ByteLength = bytes.LongLength, LastWriteTimeUtc = File.GetLastWriteTimeUtc(fullPath),
                Sha256Hex = Convert.ToHexString(SHA256.HashData(bytes)).ToLowerInvariant(),
            });
        }

        public static InboxLineEndingStyle DetectLineEndingStyle(string? text)
        {
            if (string.IsNullOrEmpty(text)) return InboxLineEndingStyle.Lf;
            bool crlf = false, lf = false, cr = false;
            for (int i = 0; i < text.Length; i++)
            {
                char ch = text[i];
                if (ch == '\r') { if (i + 1 < text.Length && text[i + 1] == '\n') { crlf = true; i++; } else cr = true; }
                else if (ch == '\n') lf = true;
                if ((crlf && (lf || cr)) || (lf && cr)) return InboxLineEndingStyle.Mixed;
            }
            return crlf ? InboxLineEndingStyle.CrLf : (cr ? InboxLineEndingStyle.Mixed : InboxLineEndingStyle.Lf);
        }

        public static byte[] EncodePreservingFormat(string content, bool hasUtf8Bom, InboxLineEndingStyle style, bool mixedDefaultCrLf = false)
        {
            string text = content ?? string.Empty;
            if (text.Length > 0 && text[0] == '\uFEFF') text = text.Substring(1);
            string lf = NormalizeToLf(text);
            string formatted = style switch
            {
                InboxLineEndingStyle.CrLf => lf.Replace("\n", "\r\n", StringComparison.Ordinal),
                InboxLineEndingStyle.Mixed => mixedDefaultCrLf ? lf.Replace("\n", "\r\n", StringComparison.Ordinal) : lf,
                _ => lf,
            };
            var enc = new UTF8Encoding(hasUtf8Bom, false);
            byte[] pre = hasUtf8Bom ? enc.GetPreamble() : Array.Empty<byte>();
            byte[] body = enc.GetBytes(formatted);
            if (pre.Length == 0) return body;
            byte[] result = new byte[pre.Length + body.Length];
            Buffer.BlockCopy(pre, 0, result, 0, pre.Length);
            Buffer.BlockCopy(body, 0, result, pre.Length, body.Length);
            return result;
        }

        public static void WriteBytesAtomically(string targetPath, byte[] bytes)
        {
            if (string.IsNullOrWhiteSpace(targetPath)) throw new ArgumentException("Target path is required.", nameof(targetPath));
            if (bytes == null) throw new ArgumentNullException(nameof(bytes));
            string fullPath = Path.GetFullPath(targetPath);
            string dir = Path.GetDirectoryName(fullPath) ?? throw new InvalidOperationException($"Cannot resolve directory for '{fullPath}'.");
            Directory.CreateDirectory(dir);
            string tempPath = Path.Combine(dir, $".{Path.GetFileName(fullPath)}.{Guid.NewGuid():N}.tmp");
            try
            {
                using (var fs = new FileStream(tempPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    fs.Write(bytes, 0, bytes.Length);
                    fs.Flush(flushToDisk: true);
                }
                var sw = Stopwatch.StartNew();
                int delayMs = 10;
                while (true)
                {
                    try
                    {
                        if (File.Exists(fullPath))
                        {
                            try { File.Replace(tempPath, fullPath, null, ignoreMetadataErrors: true); }
                            catch (PlatformNotSupportedException) { File.Move(tempPath, fullPath, overwrite: true); }
                        }
                        else File.Move(tempPath, fullPath, overwrite: false);
                        return;
                    }
                    catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
                    {
                        if (sw.ElapsedMilliseconds >= ReplaceTimeoutMs) throw;
                        Thread.Sleep(delayMs);
                        if (delayMs < 100) delayMs *= 2;
                    }
                }
            }
            catch { try { if (File.Exists(tempPath)) File.Delete(tempPath); } catch { } throw; }
        }

        public static bool AssertStatusHeaderUnchanged(string originalLfText, string proposedLfText, out string message)
        {
            string orig = ExtractStatusHeaderValue(originalLfText);
            string prop = ExtractStatusHeaderValue(proposedLfText);
            if (!string.Equals(orig, prop, StringComparison.Ordinal))
            {
                message = $"Safety guard refused write: '**Status:**' header changed from '{orig}' to '{prop}'. Status changes must go through update.ps1.";
                return false;
            }
            message = string.Empty;
            return true;
        }

        public InboxSpecWriteResult ApproveSpec(string specPath, string? ownerWords = null, string? statusNote = null,
            string? updatedRaw = null, string? approvalSummary = null, InboxSpecFingerprint? expectedFingerprint = null)
        {
            string today = _clock().ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            return MutateSpec(specPath, expectedFingerprint, (lines, msg) =>
            {
                string words = InboxQuizSpecParser.FlattenText(ownerWords);
                string summary = InboxQuizSpecParser.FlattenText(approvalSummary);
                if (string.IsNullOrEmpty(summary)) summary = InboxQuizSpecParser.ParseNoteApprovals(statusNote).FirstOrDefault() ?? "specification proposal";
                string suffix = string.IsNullOrEmpty(words) ? $" - approved {today}" : $" - approved {today}: {words}";
                if (!MarkOwnerApproveBullet(lines, summary, suffix, today, out string resolved))
                {
                    InsertOwnerInputBullet(lines, $"- **APPROVE:** {summary}{suffix}");
                    resolved = summary;
                }
                AppendQuizDecision(lines, today, $"APPROVE: {resolved}", string.IsNullOrEmpty(words) ? $"approved {today}" : $"approved {today}: {words}");
                List<string> remaining = ComputeRemainingOpenItems(statusNote, updatedRaw, lines, null);
                bool settled = remaining.Count == 0;
                if (settled) StampNewestOpenQuestionBlockAnswered(lines, today, statusNote, Array.Empty<string>(), createIfMissing: false);
                msg.Value = settled ? $"Recorded approval ({today})." : $"Recorded approval ({today}); {remaining.Count} open item(s) remain.";
                return (lines, settled, remaining, false, false);
            });
        }

        public InboxSpecWriteResult RequestSpecChanges(string specPath, string feedbackText, string? statusNote = null,
            string? updatedRaw = null, InboxSpecFingerprint? expectedFingerprint = null)
        {
            string feedback = InboxQuizSpecParser.FlattenText(feedbackText);
            if (string.IsNullOrWhiteSpace(feedback)) return ValidationFail(specPath, "Owner feedback text is required to request spec changes.");
            string today = _clock().ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            return MutateSpec(specPath, expectedFingerprint, (lines, msg) =>
            {
                InsertOwnerInputBullet(lines, $"- **Owner feedback ({today}):** {feedback}");
                AppendQuizDecision(lines, today, "APPROVE: changes requested", feedback);
                List<string> remaining = ComputeRemainingOpenItems(statusNote, updatedRaw, lines, null);
                if (remaining.Count == 0) remaining.Add($"APPROVE: {InboxQuizSpecParser.ParseNoteApprovals(statusNote).FirstOrDefault() ?? "specification approval"}");
                msg.Value = $"Recorded requested changes ({today}); ticket stays in BlockQuestions.";
                return (lines, false, remaining, false, false);
            });
        }

        public InboxSpecWriteResult RejectSpec(string specPath, string reason, string? approvalSummary = null, InboxSpecFingerprint? expectedFingerprint = null)
        {
            string cleanReason = InboxQuizSpecParser.FlattenText(reason);
            if (string.IsNullOrWhiteSpace(cleanReason)) return ValidationFail(specPath, "A non-empty reason is required to reject a specification.");
            const string prefix = "not needed: ";
            if (prefix.Length + cleanReason.Length > 300) return ValidationFail(specPath, $"Rejection reason exceeds {300 - prefix.Length} characters.");
            string today = _clock().ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            return MutateSpec(specPath, expectedFingerprint, (lines, msg) =>
            {
                string summary = InboxQuizSpecParser.FlattenText(approvalSummary);
                AppendQuizDecision(lines, today, $"APPROVE: {(string.IsNullOrEmpty(summary) ? "specification proposal" : summary)}", $"rejected ({prefix}{cleanReason})");
                msg.Value = $"Recorded rejection decision ({today}).";
                return (lines, false, Array.Empty<string>(), false, false);
            });
        }

        public InboxSpecWriteResult RecordQuestionAnswer(string specPath, string questionText, string answerText, string? reason = null,
            string? statusNote = null, string? updatedRaw = null, IEnumerable<string>? idPrefixes = null, InboxSpecFingerprint? expectedFingerprint = null)
        {
            string cleanQ = InboxQuizSpecParser.FlattenText(questionText);
            string cleanA = InboxQuizSpecParser.FlattenText(answerText);
            if (string.IsNullOrWhiteSpace(cleanQ)) return ValidationFail(specPath, "Question text is required.");
            if (string.IsNullOrWhiteSpace(cleanA)) return ValidationFail(specPath, "Explicit answer text is required; questions are never auto-answered.");
            string cleanR = InboxQuizSpecParser.FlattenText(reason);
            string[] prefixes = idPrefixes?.Where(p => !string.IsNullOrEmpty(p)).ToArray() ?? Array.Empty<string>();
            string today = _clock().ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            return MutateSpec(specPath, expectedFingerprint, (lines, msg) =>
            {
                string resolvedQ = ResolveTicketQuestionText(cleanQ, statusNote, lines, prefixes);
                AppendQuizDecision(lines, today, $"Q: {resolvedQ}", string.IsNullOrEmpty(cleanR) ? cleanA : $"{cleanA} ({cleanR})");
                List<string> remaining = ComputeRemainingOpenItems(statusNote, updatedRaw, lines, prefixes);
                bool settled = remaining.Count == 0;
                if (settled) StampNewestOpenQuestionBlockAnswered(lines, today, statusNote, new[] { resolvedQ }, createIfMissing: true);
                msg.Value = settled ? $"Recorded answer and marked question block answered ({today})." : $"Recorded answer ({today}); {remaining.Count} open item(s) remain.";
                return (lines, settled, remaining, false, false);
            });
        }

        public InboxSpecWriteResult RecordOwnerActionDone(string specPath, string actionText, string observedResult,
            string? statusNote = null, string? updatedRaw = null, IEnumerable<string>? idPrefixes = null, InboxSpecFingerprint? expectedFingerprint = null)
        {
            string cleanAct = InboxQuizSpecParser.FlattenText(actionText);
            string cleanRes = InboxQuizSpecParser.FlattenText(observedResult);
            if (string.IsNullOrWhiteSpace(cleanAct)) return ValidationFail(specPath, "Owner action text is required.");
            if (string.IsNullOrWhiteSpace(cleanRes)) return ValidationFail(specPath, "A non-empty observed result is required to mark a DO: action done.");
            string[] prefixes = idPrefixes?.Where(p => !string.IsNullOrEmpty(p)).ToArray() ?? Array.Empty<string>();
            string today = _clock().ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            return MutateSpec(specPath, expectedFingerprint, (lines, msg) =>
            {
                string suffix = $" - done {today}: {cleanRes}";
                if (!MarkOwnerDoBullet(lines, cleanAct, suffix, prefixes, out string resolved))
                {
                    InsertOwnerInputBullet(lines, $"- **DO:** {cleanAct}{suffix}");
                    resolved = cleanAct;
                }
                AppendQuizDecision(lines, today, $"DO: {resolved}", $"done ({cleanRes})");
                List<string> remaining = ComputeRemainingOpenItems(statusNote, updatedRaw, lines, prefixes);
                bool settled = remaining.Count == 0;
                if (settled) StampNewestOpenQuestionBlockAnswered(lines, today, statusNote, Array.Empty<string>(), createIfMissing: false);
                msg.Value = settled ? $"Marked DO: action done ({today}); all owner items settled." : $"Marked DO: action done ({today}); {remaining.Count} open item(s) remain.";
                return (lines, settled, remaining, false, false);
            });
        }

        public InboxSpecWriteResult RecordManualTestResult(string specPath, bool passed, string? notes = null,
            IReadOnlyList<string>? attachmentSourcePaths = null, byte[]? clipboardPngBytes = null,
            string? clipboardFileName = null, InboxSpecFingerprint? expectedFingerprint = null)
        {
            if (string.IsNullOrWhiteSpace(specPath)) return ValidationFail(specPath ?? string.Empty, "Spec path is required.");
            string cleanNotes = InboxQuizSpecParser.FlattenText(notes);
            if (!passed && string.IsNullOrWhiteSpace(cleanNotes)) return ValidationFail(specPath, "Failure notes are required when recording a failed manual test.");

            string fullPath = Path.GetFullPath(specPath);
            if (!File.Exists(fullPath)) return new InboxSpecWriteResult { Outcome = expectedFingerprint != null ? InboxSpecWriteOutcome.ConflictDetected : InboxSpecWriteOutcome.Failed, SpecPath = fullPath, Message = $"Spec file not found: {fullPath}" };

            var validSources = new List<string>();
            if (attachmentSourcePaths != null)
            {
                foreach (string src in attachmentSourcePaths)
                {
                    if (string.IsNullOrWhiteSpace(src)) continue;
                    string sf = Path.GetFullPath(src.Trim());
                    if (Directory.Exists(sf)) return ValidationFail(fullPath, $"Attachment '{sf}' is a directory.");
                    if (!File.Exists(sf)) return ValidationFail(fullPath, $"Attachment '{sf}' does not exist.");
                    validSources.Add(sf);
                }
            }
            if (clipboardPngBytes != null && clipboardPngBytes.Length > 0 && !HasPngSignature(clipboardPngBytes))
                return ValidationFail(fullPath, "Clipboard image bytes do not start with a valid PNG signature.");

            string rawText; InboxSpecFingerprint diskFp;
            try { (rawText, diskFp) = ReadSpecAndFingerprint(fullPath); }
            catch (Exception ex) { return new InboxSpecWriteResult { Outcome = InboxSpecWriteOutcome.Failed, SpecPath = fullPath, Message = ex.Message }; }
            if (expectedFingerprint != null && !expectedFingerprint.Matches(diskFp))
                return new InboxSpecWriteResult { Outcome = InboxSpecWriteOutcome.ConflictDetected, SpecPath = fullPath, Message = "Spec file changed on disk since it was loaded; refusing silent overwrite." };

            DateTimeOffset now = _clock();
            string today = now.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            string auditStamp = now.ToString("yy-MM-dd HH:mm", CultureInfo.InvariantCulture);
            string specDir = Path.GetDirectoryName(fullPath) ?? string.Empty;
            string ticketFolder = Path.GetFileNameWithoutExtension(fullPath);
            string attachDir = Path.Combine(specDir, ticketFolder, "attachments");
            var copied = new List<string>(); var specLinks = new List<string>(); var evLinks = new List<string>();

            try
            {
                void AddAttachment(string baseName, Action<Stream> writeAction)
                {
                    string clean = SanitizeFileName(baseName);
                    string dest = CopyFileUnique(attachDir, clean, writeAction);
                    copied.Add(dest);
                    string destName = Path.GetFileName(dest);
                    string label = EscapeMarkdownLabel(clean);
                    specLinks.Add($"[{label}]({Uri.EscapeDataString(ticketFolder)}/attachments/{Uri.EscapeDataString(destName)})");
                    evLinks.Add($"[{label}](../attachments/{Uri.EscapeDataString(destName)})");
                }
                foreach (string sf in validSources)
                {
                    string clean = SanitizeFileName(Path.GetFileName(sf));
                    string dest = PqFileEngineBridge.CopyFileUnique(sf, attachDir, clean, MaxUniqueAttachmentAttempts);
                    copied.Add(dest);
                    string destName = Path.GetFileName(dest);
                    string label = EscapeMarkdownLabel(clean);
                    specLinks.Add($"[{label}]({Uri.EscapeDataString(ticketFolder)}/attachments/{Uri.EscapeDataString(destName)})");
                    evLinks.Add($"[{label}](../attachments/{Uri.EscapeDataString(destName)})");
                }
                if (clipboardPngBytes != null && clipboardPngBytes.Length > 0)
                {
                    string name = string.IsNullOrWhiteSpace(clipboardFileName) ? $"clipboard-{now.ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture)}.png" : clipboardFileName.Trim();
                    AddAttachment(name, output => output.Write(clipboardPngBytes, 0, clipboardPngBytes.Length));
                }
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            { return new InboxSpecWriteResult { Outcome = InboxSpecWriteOutcome.Failed, SpecPath = fullPath, Message = $"Failed to copy attachment: {ex.Message}", CopiedAttachmentPaths = copied }; }

            string evLogPath = Path.Combine(specDir, ticketFolder, "evidence", "log.md");
            var sb = new StringBuilder();
            sb.Append("## ").Append(today).Append(" - manual test ").Append(passed ? "PASS" : "FAIL").Append("\n\n- Result: ").Append(passed ? "PASS" : "FAIL").Append('\n');
            if (!string.IsNullOrEmpty(cleanNotes)) sb.Append("- Notes: ").Append(cleanNotes).Append('\n');
            foreach (string l in evLinks) sb.Append("- Attachment: ").Append(l).Append('\n');
            sb.Append('\n');
            try { AppendEvidenceLog(evLogPath, sb.ToString()); }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            { return new InboxSpecWriteResult { Outcome = InboxSpecWriteOutcome.Failed, SpecPath = fullPath, Message = $"Failed to update evidence log: {ex.Message}", CopiedAttachmentPaths = copied, AttachmentMarkdownLinks = specLinks }; }

            string origLf = NormalizeToLf(rawText);
            bool trailingNl = origLf.EndsWith('\n');
            List<string> lines = SplitLinesPreservingEmpty(origLf);
            EnsureEvidenceLinkLine(lines, $"{Uri.EscapeDataString(ticketFolder)}/evidence/log.md");
            (bool openRel, bool cleanAud) = UpdateLastAuditForManualTest(lines, passed, today, auditStamp, cleanNotes, specLinks);
            string propLf = string.Join('\n', lines) + (trailingNl ? "\n" : string.Empty);
            if (!AssertStatusHeaderUnchanged(origLf, propLf, out string safetyMsg))
                return new InboxSpecWriteResult { Outcome = InboxSpecWriteOutcome.SafetyViolation, SpecPath = fullPath, Message = safetyMsg };

            try
            {
                WriteBytesAtomically(fullPath, EncodePreservingFormat(propLf, diskFp.HasUtf8Bom, diskFp.LineEndingStyle, rawText.Contains("\r\n", StringComparison.Ordinal)));
                return new InboxSpecWriteResult
                {
                    Outcome = InboxSpecWriteOutcome.Written, SpecPath = fullPath, UpdatedFingerprint = CaptureFingerprint(fullPath),
                    Message = $"Recorded manual test {(passed ? "PASS" : "FAIL")} ({today}).", AllItemsSettled = passed,
                    CopiedAttachmentPaths = copied, AttachmentMarkdownLinks = specLinks, EvidenceLogPath = evLogPath,
                    HasOpenReleaseItems = openRel, HasCleanAuditForVerified = cleanAud,
                };
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            { return new InboxSpecWriteResult { Outcome = InboxSpecWriteOutcome.Failed, SpecPath = fullPath, Message = $"Failed to write spec file: {ex.Message}", CopiedAttachmentPaths = copied, AttachmentMarkdownLinks = specLinks, EvidenceLogPath = evLogPath }; }
        }

        private sealed class MessageBox { public string Value = string.Empty; }

        private InboxSpecWriteResult MutateSpec(string specPath, InboxSpecFingerprint? expectedFingerprint,
            Func<List<string>, MessageBox, (List<string> Lines, bool Settled, IReadOnlyList<string> Remaining, bool OpenRel, bool CleanAud)> transform)
        {
            if (string.IsNullOrWhiteSpace(specPath)) return ValidationFail(specPath ?? string.Empty, "Spec path is required.");
            string fullPath = Path.GetFullPath(specPath);
            if (!File.Exists(fullPath)) return new InboxSpecWriteResult { Outcome = expectedFingerprint != null ? InboxSpecWriteOutcome.ConflictDetected : InboxSpecWriteOutcome.Failed, SpecPath = fullPath, Message = $"Spec file not found: {fullPath}" };

            string rawText; InboxSpecFingerprint diskFp;
            try { (rawText, diskFp) = ReadSpecAndFingerprint(fullPath); }
            catch (Exception ex) { return new InboxSpecWriteResult { Outcome = InboxSpecWriteOutcome.Failed, SpecPath = fullPath, Message = ex.Message }; }
            if (expectedFingerprint != null && !expectedFingerprint.Matches(diskFp))
                return new InboxSpecWriteResult { Outcome = InboxSpecWriteOutcome.ConflictDetected, SpecPath = fullPath, Message = "Spec file changed on disk since it was loaded; refusing silent overwrite." };

            string origLf = NormalizeToLf(rawText);
            bool trailingNl = origLf.EndsWith('\n');
            var msg = new MessageBox();
            (List<string> newLines, bool settled, IReadOnlyList<string> remaining, bool openRel, bool cleanAud) = transform(SplitLinesPreservingEmpty(origLf), msg);
            string propLf = string.Join('\n', newLines) + (trailingNl ? "\n" : string.Empty);
            if (!AssertStatusHeaderUnchanged(origLf, propLf, out string safetyMsg))
                return new InboxSpecWriteResult { Outcome = InboxSpecWriteOutcome.SafetyViolation, SpecPath = fullPath, Message = safetyMsg };

            try
            {
                WriteBytesAtomically(fullPath, EncodePreservingFormat(propLf, diskFp.HasUtf8Bom, diskFp.LineEndingStyle, rawText.Contains("\r\n", StringComparison.Ordinal)));
                return new InboxSpecWriteResult
                {
                    Outcome = InboxSpecWriteOutcome.Written, SpecPath = fullPath, UpdatedFingerprint = CaptureFingerprint(fullPath),
                    Message = msg.Value, AllItemsSettled = settled, RemainingOpenNoteItems = remaining, HasOpenReleaseItems = openRel, HasCleanAuditForVerified = cleanAud,
                };
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            { return new InboxSpecWriteResult { Outcome = InboxSpecWriteOutcome.Failed, SpecPath = fullPath, Message = $"Failed to save spec file: {ex.Message}" }; }
        }

        private static InboxSpecWriteResult ValidationFail(string path, string msg) =>
            new InboxSpecWriteResult { Outcome = InboxSpecWriteOutcome.ValidationFailed, SpecPath = path, Message = msg };

        private static string ExtractStatusHeaderValue(string lfText)
        {
            bool inFence = false; string fence = string.Empty;
            foreach (string line in (lfText ?? string.Empty).Split('\n'))
            {
                Match fm = FenceLineRegex.Match(line);
                if (fm.Success)
                {
                    string m = fm.Groups[1].Value;
                    if (!inFence) { inFence = true; fence = m; }
                    else if (m[0] == fence[0] && m.Length >= fence.Length) { inFence = false; fence = string.Empty; }
                    continue;
                }
                if (inFence) continue;
                if (line.StartsWith("## ", StringComparison.Ordinal)) break;
                Match sm = StatusHeaderRegex.Match(line);
                if (sm.Success) return sm.Groups["val"].Value.Trim();
            }
            return string.Empty;
        }

        private static bool MarkOwnerApproveBullet(List<string> lines, string hint, string suffix, string today, out string resolved)
        {
            resolved = hint;
            (int start, int end, _) = FindOwnerInputsSection(lines);
            if (start < 0) return false;
            int fallback = -1; string hintFlat = InboxQuizSpecParser.FlattenText(hint);
            for (int i = start + 1; i < end; i++)
            {
                Match m = OwnerApproveLineRegex.Match(lines[i]);
                if (!m.Success || OwnerApprovedMarkRegex.IsMatch(m.Groups[2].Value)) continue;
                string cleaned = InvalidApproveMarkRegex.Replace(m.Groups[2].Value, string.Empty);
                if (string.Equals(InboxQuizSpecParser.FlattenText(cleaned), hintFlat, StringComparison.OrdinalIgnoreCase))
                { lines[i] = m.Groups[1].Value + cleaned.TrimEnd() + suffix; resolved = InboxQuizSpecParser.FlattenText(cleaned); return true; }
                if (fallback < 0) fallback = i;
            }
            if (fallback >= 0)
            {
                Match m = OwnerApproveLineRegex.Match(lines[fallback]);
                string cleaned = InvalidApproveMarkRegex.Replace(m.Groups[2].Value, string.Empty);
                lines[fallback] = m.Groups[1].Value + cleaned.TrimEnd() + suffix; resolved = InboxQuizSpecParser.FlattenText(cleaned); return true;
            }
            for (int i = start + 1; i < end; i++)
            {
                Match m = OwnerApproveLineRegex.Match(lines[i]);
                if (!m.Success) continue;
                Match am = OwnerApprovedMarkRegex.Match(m.Groups[2].Value);
                if (am.Success && string.CompareOrdinal(am.Groups[2].Value, today) >= 0) { resolved = InboxQuizSpecParser.FlattenText(am.Groups[1].Value); return true; }
            }
            return false;
        }

        private static bool MarkOwnerDoBullet(List<string> lines, string hint, string suffix, string[] prefixes, out string resolved)
        {
            resolved = hint;
            (int start, int end, _) = FindOwnerInputsSection(lines);
            if (start < 0) return false;
            string tKey = InboxQuizSpecParser.ComputeShareKey(hint, prefixes);
            string tFlat = InboxQuizSpecParser.FlattenText(hint);
            int fuzzy = -1;
            for (int i = start + 1; i < end; i++)
            {
                Match m = OwnerDoLineRegex.Match(lines[i]);
                if (!m.Success || OwnerDoMarkRegex.IsMatch(m.Groups[2].Value)) continue;
                string flat = InboxQuizSpecParser.FlattenText(m.Groups[2].Value);
                if (string.Equals(flat, tFlat, StringComparison.OrdinalIgnoreCase)) { lines[i] = m.Groups[1].Value + m.Groups[2].Value.TrimEnd() + suffix; resolved = flat; return true; }
                if (fuzzy < 0 && string.Equals(InboxQuizSpecParser.ComputeShareKey(flat, prefixes), tKey, StringComparison.Ordinal)) fuzzy = i;
            }
            if (fuzzy >= 0)
            {
                Match m = OwnerDoLineRegex.Match(lines[fuzzy]);
                lines[fuzzy] = m.Groups[1].Value + m.Groups[2].Value.TrimEnd() + suffix; resolved = InboxQuizSpecParser.FlattenText(m.Groups[2].Value); return true;
            }
            return false;
        }

        private static (int Start, int End, int Level) FindOwnerInputsSection(List<string> lines)
        {
            for (int i = 0; i < lines.Count; i++)
            {
                Match oh = OwnerInputsHeadingRegex.Match(lines[i]);
                if (!oh.Success) continue;
                int level = oh.Groups[1].Value.Length;
                return (i, FindSectionEnd(lines, i, level), level);
            }
            return (-1, -1, 0);
        }

        private static int FindSectionEnd(List<string> lines, int startIdx, int maxLevel)
        {
            for (int i = startIdx + 1; i < lines.Count; i++)
            {
                Match h = AnyHeadingRegex.Match(lines[i]);
                if (h.Success && h.Groups[1].Value.Length <= maxLevel) return i;
            }
            return lines.Count;
        }

        private static void InsertOwnerInputBullet(List<string> lines, string bulletLine)
        {
            (int start, int end, _) = FindOwnerInputsSection(lines);
            if (start < 0)
            {
                int at = FindPreferredSectionInsertIndex(lines);
                var blk = new List<string>();
                if (at > 0 && !string.IsNullOrWhiteSpace(lines[at - 1])) blk.Add(string.Empty);
                blk.AddRange(new[] { "### 3.3 Owner inputs (Approval gate)", string.Empty, "- **Related tickets:** none", bulletLine });
                if (at < lines.Count && !string.IsNullOrWhiteSpace(lines[at])) blk.Add(string.Empty);
                lines.InsertRange(at, blk);
                return;
            }
            int pos = end;
            while (pos > start + 1 && string.IsNullOrWhiteSpace(lines[pos - 1])) pos--;
            lines.Insert(pos, bulletLine);
        }

        private static void AppendQuizDecision(List<string> lines, string today, string subject, string answer)
        {
            string entry = $"- {subject} -> {answer}";
            for (int i = 0; i < lines.Count; i++)
            {
                Match hm = DecisionHeadingRegex.Match(lines[i]);
                if (!hm.Success || !string.Equals(hm.Groups[1].Value, today, StringComparison.Ordinal)) continue;
                int pos = FindSectionEnd(lines, i, 3);
                while (pos > i + 1 && string.IsNullOrWhiteSpace(lines[pos - 1])) pos--;
                lines.Insert(pos, entry);
                return;
            }
            int at = FindQuizSectionInsertIndex(lines);
            var blk = new List<string>();
            if (at > 0 && !string.IsNullOrWhiteSpace(lines[at - 1])) blk.Add(string.Empty);
            blk.AddRange(new[] { $"### Quiz decisions ({today})", string.Empty, entry });
            if (at < lines.Count && !string.IsNullOrWhiteSpace(lines[at])) blk.Add(string.Empty);
            lines.InsertRange(at, blk);
        }

        private static int FindQuizSectionInsertIndex(List<string> lines)
        {
            int lastQEnd = -1;
            for (int i = 0; i < lines.Count; i++)
                if (QuestionHeadingRegex.IsMatch(lines[i])) lastQEnd = FindSectionEnd(lines, i, 3);
            if (lastQEnd >= 0) return lastQEnd;
            (_, int ownerEnd, _) = FindOwnerInputsSection(lines);
            return ownerEnd >= 0 ? ownerEnd : FindPreferredSectionInsertIndex(lines);
        }

        private static int FindPreferredSectionInsertIndex(List<string> lines)
        {
            for (int i = 0; i < lines.Count; i++)
                if (Section10OrLaterRegex.IsMatch(lines[i])) return i;
            return lines.Count;
        }

        private static string ResolveTicketQuestionText(string cleanQ, string? statusNote, List<string> lines, string[] prefixes)
        {
            string tKey = InboxQuizSpecParser.ComputeShareKey(cleanQ, prefixes);
            var candidates = new List<string>(InboxQuizSpecParser.ParseNoteQuestions(statusNote));
            foreach (ParsedQuestionBlock b in InboxQuizSpecParser.ParseQuestionBlocks(lines))
                if (!b.IsAnswered) candidates.AddRange(b.Questions);
            foreach (string c in candidates) { string f = InboxQuizSpecParser.FlattenText(c); if (string.Equals(f, cleanQ, StringComparison.Ordinal)) return f; }
            foreach (string c in candidates) { string f = InboxQuizSpecParser.FlattenText(c); if (string.Equals(InboxQuizSpecParser.ComputeShareKey(f, prefixes), tKey, StringComparison.Ordinal)) return f; }
            return cleanQ;
        }

        private static List<string> ComputeRemainingOpenItems(string? statusNote, string? updatedRaw, List<string> lines, string[]? prefixes)
        {
            ParsedOpenQuizSources src = InboxQuizSpecParser.ParseOpenQuizSources(statusNote, updatedRaw, lines, includeCurrentBlock: true);
            var decidedFlat = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var decidedKeys = new HashSet<string>(StringComparer.Ordinal);
            foreach (ParsedDecisionBlock db in InboxQuizSpecParser.ParseDecisionBlocks(lines))
            {
                if (!string.IsNullOrEmpty(src.EntryDay) && string.CompareOrdinal(db.Date, src.EntryDay) < 0) continue;
                foreach (ParsedDecisionEntry e in db.Entries)
                {
                    if (!QPrefixStripRegex.IsMatch(e.Subject) && (DoPrefixStripRegex.IsMatch(e.Subject) || !e.Subject.TrimEnd().EndsWith('?'))) continue;
                    string s = InboxQuizSpecParser.FlattenText(QPrefixStripRegex.Replace(e.Subject, string.Empty));
                    decidedFlat.Add(s); decidedKeys.Add(InboxQuizSpecParser.ComputeShareKey(s, prefixes));
                }
            }
            var remaining = new List<string>(); var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            void Add(string tok) { if (seen.Add(tok)) remaining.Add(tok); }
            foreach (string q in src.NoteQuestions.Concat(src.BlockQuestions))
            {
                string f = InboxQuizSpecParser.FlattenText(q);
                if (!string.IsNullOrEmpty(f) && !decidedFlat.Contains(f) && !decidedKeys.Contains(InboxQuizSpecParser.ComputeShareKey(f, prefixes))) Add($"Q: {f}");
            }
            foreach (string a in src.OwnerActions.Concat(src.NoteActions).Concat(src.DeferredActions).Concat(src.BlockActions))
            { string f = InboxQuizSpecParser.FlattenText(a); if (!string.IsNullOrEmpty(f)) Add($"DO: {f}"); }
            foreach (string ap in src.OwnerApprovals.Concat(src.NoteApprovals).Concat(src.BlockApprovals))
            { string f = InboxQuizSpecParser.FlattenText(ap); if (!string.IsNullOrEmpty(f)) Add($"APPROVE: {f}"); }
            return remaining;
        }

        private static void StampNewestOpenQuestionBlockAnswered(List<string> lines, string today, string? statusNote, IReadOnlyList<string> extraQ, bool createIfMissing)
        {
            string entryDay = InboxQuizSpecParser.GetEntryDay(string.Empty, lines);
            int targetIdx = -1, targetEnd = -1; string targetDate = string.Empty, targetVer = string.Empty;
            for (int i = 0; i < lines.Count; i++)
            {
                Match hm = QuestionHeadingRegex.Match(lines[i]);
                if (!hm.Success || QuestionAnsweredSuffixRegex.IsMatch(hm.Groups[3].Value)) continue;
                string d = hm.Groups[2].Value;
                if (targetIdx < 0 || string.CompareOrdinal(d, targetDate) >= 0)
                { targetIdx = i; targetEnd = FindSectionEnd(lines, i, 3); targetDate = d; targetVer = hm.Groups[1].Value; }
            }
            IReadOnlyList<string> noteQ = InboxQuizSpecParser.ParseNoteQuestions(statusNote);
            bool isCurrent = targetIdx >= 0 && targetVer == "v1" && (string.IsNullOrEmpty(entryDay) || string.CompareOrdinal(targetDate, entryDay) >= 0);
            if (isCurrent)
            {
                var existing = new HashSet<string>(StringComparer.Ordinal);
                for (int k = targetIdx + 1; k < targetEnd; k++)
                { Match qm = BlockQItemRegex.Match(lines[k]); if (qm.Success) existing.Add(InboxQuizSpecParser.FlattenText(qm.Groups[1].Value)); }
                var add = noteQ.Select(InboxQuizSpecParser.FlattenText).Where(f => !string.IsNullOrEmpty(f) && existing.Add(f)).Select(f => $"- Q: {f}").ToList();
                if (add.Count > 0) { int pos = targetEnd; while (pos > targetIdx + 1 && string.IsNullOrWhiteSpace(lines[pos - 1])) pos--; lines.InsertRange(pos, add); }
                lines[targetIdx] = lines[targetIdx].TrimEnd() + $" - answered {today}";
                return;
            }
            if (targetIdx >= 0 && !createIfMissing) { lines[targetIdx] = lines[targetIdx].TrimEnd() + $" - answered {today}"; return; }
            if (!createIfMissing) return;
            var seenQ = new HashSet<string>(StringComparer.Ordinal);
            var qLines = noteQ.Concat(extraQ).Select(InboxQuizSpecParser.FlattenText).Where(f => !string.IsNullOrEmpty(f) && seenQ.Add(f)).Select(f => $"- Q: {f}").ToList();
            if (qLines.Count == 0) return;
            int at = lines.FindIndex(l => DecisionHeadingRegex.IsMatch(l));
            if (at < 0) at = FindQuizSectionInsertIndex(lines);
            var blk = new List<string>();
            if (at > 0 && !string.IsNullOrWhiteSpace(lines[at - 1])) blk.Add(string.Empty);
            blk.Add($"### Questions (v1, {today}) - answered {today}"); blk.Add(string.Empty); blk.AddRange(qLines);
            if (at < lines.Count && !string.IsNullOrWhiteSpace(lines[at])) blk.Add(string.Empty);
            lines.InsertRange(at, blk);
        }

        private static void EnsureEvidenceLinkLine(List<string> lines, string relPath)
        {
            if (lines.Any(l => EvidenceLinkLineRegex.IsMatch(l))) return;
            string line = $"Evidence: [evidence log]({relPath})";
            int at = lines.FindIndex(l => AuditHeadingRegex.IsMatch(l));
            if (at >= 0)
            {
                if (at > 0 && !string.IsNullOrWhiteSpace(lines[at - 1])) { lines.Insert(at, string.Empty); at++; }
                lines.Insert(at, line); lines.Insert(at + 1, string.Empty); return;
            }
            if (lines.Count > 0 && !string.IsNullOrWhiteSpace(lines[^1])) lines.Add(string.Empty);
            lines.Add(line);
        }

        private static (bool OpenRelease, bool CleanForVerified) UpdateLastAuditForManualTest(
            List<string> lines, bool passed, string today, string auditStamp, string cleanNotes, IReadOnlyList<string> links)
        {
            string outcomeLine = passed
                ? $"- [x] Manual test PASS ({today}): {(string.IsNullOrEmpty(cleanNotes) ? "verified by owner" : cleanNotes)}"
                : $"- FAIL ({today}): {cleanNotes}";
            if (links.Count > 0) outcomeLine += " - " + string.Join(", ", links);

            int start = lines.FindIndex(l => AuditHeadingRegex.IsMatch(l));
            if (start < 0)
            {
                if (lines.Count > 0 && !string.IsNullOrWhiteSpace(lines[^1])) lines.Add(string.Empty);
                start = lines.Count;
                lines.AddRange(new[] { "## Last Audit", string.Empty, $"**Date:** {auditStamp} | **Mode:** sweep | **Outcome:** {(passed ? "Implemented" : "Partial")}",
                    $"**Counts:** PASS {(passed ? 1 : 0)} | WARN 0 | FAIL {(passed ? 0 : 1)} | MANUAL 0 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 0", string.Empty });
                if (passed) lines.AddRange(new[] { "### Checks run", $"- No fast check applies: Manual owner device test verified in PQShell on {today}", string.Empty });
                lines.AddRange(new[] { "### Manual / on-target", outcomeLine });
                return EvaluateAuditStatus(lines, start, lines.Count);
            }

            int end = FindSectionEnd(lines, start, 2);
            int manIdx = FindSubHeading(lines, start, end, SubHeadingManualRegex);
            if (manIdx >= 0)
            {
                int manEnd = Math.Min(end, FindSectionEnd(lines, manIdx, 3));
                if (passed)
                    for (int i = manIdx + 1; i < manEnd; i++)
                        if (lines[i].TrimStart().StartsWith("- [ ] ", StringComparison.Ordinal))
                            lines[i] = Regex.Replace(lines[i], @"^(\s*-\s+)\[ \]", "$1[x]", RegexOptions.CultureInvariant);
                int pos = manEnd; while (pos > manIdx + 1 && string.IsNullOrWhiteSpace(lines[pos - 1])) pos--;
                lines.Insert(pos, outcomeLine); end++;
            }
            else
            {
                int pos = end; while (pos > start + 1 && string.IsNullOrWhiteSpace(lines[pos - 1])) pos--;
                lines.InsertRange(pos, new[] { string.Empty, "### Manual / on-target", outcomeLine }); end += 3;
            }

            if (passed)
            {
                bool hasExec = false, hasNoCheck = false;
                for (int i = start + 1; i < end; i++)
                {
                    Match em = ExecutedCheckRegex.Match(lines[i]);
                    if (em.Success && !IsBareExistenceCommand(em.Groups[1].Value)) hasExec = true;
                    if (lines[i].Contains("No fast check applies:", StringComparison.OrdinalIgnoreCase) || lines[i].Contains("No check applies:", StringComparison.OrdinalIgnoreCase)) hasNoCheck = true;
                }
                if (!hasExec && !hasNoCheck)
                {
                    string exLine = $"- No fast check applies: Manual owner device test verified in PQShell on {today}";
                    int chkIdx = FindSubHeading(lines, start, end, SubHeadingChecksRegex);
                    if (chkIdx >= 0) { int pos = Math.Min(end, FindSectionEnd(lines, chkIdx, 3)); while (pos > chkIdx + 1 && string.IsNullOrWhiteSpace(lines[pos - 1])) pos--; lines.Insert(pos, exLine); end++; }
                    else { int pos = end; while (pos > start + 1 && string.IsNullOrWhiteSpace(lines[pos - 1])) pos--; lines.InsertRange(pos, new[] { string.Empty, "### Checks run", exLine }); end += 3; }
                }
            }

            int countsIdx = -1;
            for (int i = start + 1; i < end; i++) if (AuditCountsLineRegex.IsMatch(lines[i])) { countsIdx = i; break; }
            if (countsIdx >= 0)
            {
                string cLine = lines[countsIdx];
                if (passed)
                {
                    int nextPass = Math.Max(1, ReadCount(AuditPassCountRegex, cLine) + ReadCount(AuditManualCountRegex, cLine));
                    cLine = AuditManualCountRegex.IsMatch(cLine) ? AuditManualCountRegex.Replace(cLine, "MANUAL 0", 1) : cLine;
                    cLine = AuditPassCountRegex.IsMatch(cLine) ? AuditPassCountRegex.Replace(cLine, $"PASS {nextPass}", 1) : cLine;
                }
                else
                {
                    int nextFail = ReadCount(AuditFailCountRegex, cLine) + 1;
                    cLine = AuditFailCountRegex.IsMatch(cLine) ? AuditFailCountRegex.Replace(cLine, $"FAIL {nextFail}", 1) : cLine;
                }
                lines[countsIdx] = cLine;
            }
            else { lines.Insert(start + 1, $"**Counts:** PASS {(passed ? 1 : 0)} | WARN 0 | FAIL {(passed ? 0 : 1)} | MANUAL 0 | UNCHECKABLE 0 | EXEMPT 0 | RELEASE 0"); end++; }

            (bool openRel, bool cleanAud) = EvaluateAuditStatus(lines, start, end);
            string dateLine = $"**Date:** {auditStamp} | **Mode:** sweep | **Outcome:** {(!passed ? "Partial" : (cleanAud && !openRel ? "Verified" : "Implemented"))}";
            int dateIdx = -1;
            for (int i = start + 1; i < end; i++) if (AuditDateLineRegex.IsMatch(lines[i])) { dateIdx = i; break; }
            if (dateIdx >= 0) lines[dateIdx] = dateLine; else lines.Insert(start + 1, dateLine);
            return (openRel, cleanAud);
        }

        private static int FindSubHeading(List<string> lines, int start, int end, Regex rx)
        {
            for (int i = start + 1; i < end; i++) if (rx.IsMatch(lines[i])) return i;
            return -1;
        }

        private static (bool OpenRelease, bool CleanForVerified) EvaluateAuditStatus(List<string> lines, int start, int end)
        {
            int relCount = 0, relItems = 0, passCount = 0, warnCount = 0, failCount = 0, execCount = 0;
            for (int i = start + 1; i < end; i++)
            {
                string line = lines[i];
                if (AuditCountsLineRegex.IsMatch(line))
                { relCount = ReadCount(AuditReleaseCountRegex, line); passCount = ReadCount(AuditPassCountRegex, line); warnCount = ReadCount(AuditWarnCountRegex, line); failCount = ReadCount(AuditFailCountRegex, line); }
                if (AuditReleaseItemRegex.IsMatch(line)) relItems++;
                Match em = ExecutedCheckRegex.Match(line);
                if (em.Success && !IsBareExistenceCommand(em.Groups[1].Value)) execCount++;
            }
            bool openRel = Math.Max(relCount, relItems) > 0;
            return (openRel, !openRel && warnCount == 0 && failCount == 0 && passCount > 0 && execCount > 0);
        }

        private static bool IsBareExistenceCommand(string command)
        {
            if (string.IsNullOrWhiteSpace(command)) return false;
            int n = 0;
            foreach (string rawSeg in Regex.Split(command.Trim(), @"\s*(?:;|&&|\|\|)\s*"))
            {
                string seg = rawSeg.Trim(); if (seg.Length == 0) continue; n++;
                string[] stages = Regex.Split(seg, @"\s*\|\s*");
                if (!BareExistenceHeadRegex.IsMatch(stages[0].Trim().Trim('(', ')').Trim())) return false;
                for (int i = 1; i < stages.Length; i++) if (!TrivialPipeSinkRegex.IsMatch(stages[i].Trim())) return false;
            }
            return n > 0;
        }

        private static int ReadCount(Regex rx, string line) { Match m = rx.Match(line); return m.Success && int.TryParse(m.Groups[1].Value, NumberStyles.Integer, CultureInfo.InvariantCulture, out int v) ? v : 0; }

        private static void AppendEvidenceLog(string logPath, string sectionMarkdown)
        {
            string existing = "# Evidence log\n\n";
            if (File.Exists(logPath))
            {
                byte[] b = ReadAllBytesShared(logPath);
                int off = b.Length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF ? 3 : 0;
                existing = new UTF8Encoding(false, false).GetString(b, off, b.Length - off);
            }
            WriteBytesAtomically(logPath, new UTF8Encoding(false, false).GetBytes(NormalizeToLf(existing).TrimEnd('\n') + "\n\n" + sectionMarkdown));
        }

        private static string CopyFileUnique(string folder, string baseName, Action<Stream> writer)
        {
            Directory.CreateDirectory(folder);
            for (int n = 1; n <= MaxUniqueAttachmentAttempts; n++)
            {
                string dest = Path.Combine(folder, n.ToString("D2", CultureInfo.InvariantCulture) + "__" + baseName);
                if (File.Exists(dest)) continue;
                FileStream fs;
                try { fs = new FileStream(dest, FileMode.CreateNew, FileAccess.Write, FileShare.None); }
                catch (IOException) when (File.Exists(dest)) { continue; }
                bool ok = false;
                try { using (fs) { writer(fs); } ok = true; return dest; }
                finally { if (!ok) { PqFileEngineBridge.DeleteFile(dest, permanent: true, noUndo: true, ignoreErrors: true); } }
            }
            throw new IOException($"No free attachment filename for '{baseName}'.");
        }

        private static byte[] ReadAllBytesShared(string fullPath)
        {
            using var fs = new FileStream(fullPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var ms = new MemoryStream(fs.Length > 0 && fs.Length <= int.MaxValue ? (int)fs.Length : 0);
            fs.CopyTo(ms); return ms.ToArray();
        }

        private static string NormalizeToLf(string text) => text.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');
        private static List<string> SplitLinesPreservingEmpty(string lf) { string b = lf.EndsWith('\n') ? lf.Substring(0, lf.Length - 1) : lf; return b.Length == 0 ? new List<string>() : b.Split('\n').ToList(); }
        private static string EscapeMarkdownLabel(string name) => name.Replace("\\", "\\\\", StringComparison.Ordinal).Replace("[", "\\[", StringComparison.Ordinal).Replace("]", "\\]", StringComparison.Ordinal);

        private static string SanitizeFileName(string name)
        {
            char[] invalid = Path.GetInvalidFileNameChars();
            var sb = new StringBuilder(name.Length);
            foreach (char c in name) sb.Append(Array.IndexOf(invalid, c) >= 0 ? '_' : c);
            string s = sb.ToString().Trim();
            return s.Length == 0 ? "attachment" : s;
        }

        private static bool HasPngSignature(byte[] bytes)
        {
            if (bytes.Length < PngSignature.Length) return false;
            for (int i = 0; i < PngSignature.Length; i++) if (bytes[i] != PngSignature[i]) return false;
            return true;
        }
    }
}
