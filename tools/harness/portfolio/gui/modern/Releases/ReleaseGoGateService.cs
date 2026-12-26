#nullable enable
// CANONR-1085 (child 3/5 of CANONR-0938): strict audited Owner Go Gate enforcing Invariants 4 and 5
// and approved Section 7.1 choice (guided attended sessions after explicit product-and-version approval).
// Persists append-only local JSONL approvals to %USERPROFILE%\.sza\portfolio\release-approvals.jsonl.
// Zero WPF, zero listening network ports (Invariant 11), zero auto-probe timers, zero subprocess launches,
// zero direct tagging, pushing, or store upload execution.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Releases
{
    public sealed class ReleaseGoGateService
    {
        public const string AuditFileName = "release-approvals.jsonl";
        public const string ModeRecordGo = "record-go";
        public const string ModeGuidedSession = "guided-session";
        public const string RequiredPreflightVerdict = "PASS";
        public const int DefaultRecentLimit = 25;
        public const int MaxRecentLimit = 500;
        public const int MaxOwnerNoteLength = 1000;

        private const int MaxAppendRetries = 3;
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);
        private static readonly Regex PathTraversalPattern = new Regex(
            @"(\.\.|[\\/])",
            RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private readonly object _writeGate = new object();
        private readonly string _portfolioRoot;
        private readonly string _auditFilePath;
        private readonly Func<DateTimeOffset> _clock;

        public ReleaseGoGateService(
            string? portfolioRoot = null,
            string? auditFilePathOverride = null,
            Func<DateTimeOffset>? clock = null)
        {
            _portfolioRoot = string.IsNullOrWhiteSpace(portfolioRoot)
                ? ResolveDefaultPortfolioRoot()
                : Path.GetFullPath(portfolioRoot.Trim());
            _auditFilePath = string.IsNullOrWhiteSpace(auditFilePathOverride)
                ? ResolveAuditFilePath(_portfolioRoot)
                : Path.GetFullPath(auditFilePathOverride.Trim());
            _clock = clock ?? (() => DateTimeOffset.UtcNow);
        }

        public string PortfolioRoot => _portfolioRoot;
        public string AuditFilePath => _auditFilePath;

        /// <summary>Resolves SZA_PORTFOLIO_ROOT or falls back to %USERPROFILE%\.sza\portfolio.</summary>
        public static string ResolveDefaultPortfolioRoot()
        {
            string? envRoot = Environment.GetEnvironmentVariable("SZA_PORTFOLIO_ROOT");
            if (!string.IsNullOrWhiteSpace(envRoot))
            {
                return Path.GetFullPath(envRoot.Trim());
            }

            string userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            if (string.IsNullOrWhiteSpace(userProfile))
            {
                userProfile = Environment.GetEnvironmentVariable("USERPROFILE") ?? string.Empty;
            }

            if (string.IsNullOrWhiteSpace(userProfile))
            {
                return Path.GetFullPath(Path.Combine(".sza", "portfolio"));
            }

            return Path.GetFullPath(Path.Combine(userProfile, ".sza", "portfolio"));
        }

        /// <summary>Returns the canonical local append-only Go approval audit trail path.</summary>
        public static string ResolveAuditFilePath(string? portfolioRoot = null)
        {
            string root = string.IsNullOrWhiteSpace(portfolioRoot)
                ? ResolveDefaultPortfolioRoot()
                : Path.GetFullPath(portfolioRoot.Trim());
            return Path.Combine(root, AuditFileName);
        }

        /// <summary>
        /// Strictly validates an Owner Go confirmation request: exact case-sensitive project key match,
        /// exact version match, explicit confirmation flag and non-empty phrase, PASS preflight verdict,
        /// and recognized mode.
        /// </summary>
        public static (bool IsValid, string Error, string NormalizedMode) ValidateRequest(
            ReleaseGoRequest? request,
            string? expectedMode = null)
        {
            if (request == null)
            {
                return (false, "Release Go request is required.", string.Empty);
            }

            string projectKey = (request.ProjectKey ?? string.Empty).Trim();
            if (projectKey.Length == 0)
            {
                return (false, "Project key is required.", string.Empty);
            }

            if (PathTraversalPattern.IsMatch(projectKey) || HasControlCharacters(projectKey))
            {
                return (false, "Project key contains invalid path or control characters.", string.Empty);
            }

            string version = (request.Version ?? string.Empty).Trim();
            if (version.Length == 0)
            {
                return (false, "Release version is required.", string.Empty);
            }

            if (HasControlCharacters(version))
            {
                return (false, "Release version contains invalid control characters.", string.Empty);
            }

            string confirmedProject = (request.ConfirmedProjectKey ?? string.Empty).Trim();
            if (!string.Equals(projectKey, confirmedProject, StringComparison.Ordinal))
            {
                return (false,
                    $"Confirmed project key '{confirmedProject}' does not match exact project key '{projectKey}'.",
                    string.Empty);
            }

            string confirmedVersion = (request.ConfirmedVersion ?? string.Empty).Trim();
            if (!string.Equals(version, confirmedVersion, StringComparison.Ordinal))
            {
                return (false,
                    $"Confirmed version '{confirmedVersion}' does not match exact version '{version}'.",
                    string.Empty);
            }

            if (!request.ExplicitConfirmed)
            {
                return (false, "Explicit owner confirmation is required.", string.Empty);
            }

            string phrase = (request.OwnerConfirmationPhrase ?? string.Empty).Trim();
            if (phrase.Length == 0)
            {
                return (false, "Owner confirmation phrase cannot be empty.", string.Empty);
            }

            string preflight = (request.PreflightVerdict ?? string.Empty).Trim();
            if (!string.Equals(preflight, RequiredPreflightVerdict, StringComparison.Ordinal))
            {
                string display = preflight.Length == 0 ? "MISSING" : preflight;
                return (false,
                    $"Preflight verdict must be exact 'PASS' before recording Owner Go (got '{display}'; Invariant 5).",
                    string.Empty);
            }

            string rawMode = (request.Mode ?? string.Empty).Trim();
            string normalizedMode;
            if (!string.IsNullOrWhiteSpace(expectedMode))
            {
                string expected = expectedMode.Trim();
                if (!IsKnownMode(expected))
                {
                    return (false, $"Unsupported expected release Go mode '{expected}'.", string.Empty);
                }

                if (rawMode.Length == 0 || string.Equals(rawMode, expected, StringComparison.Ordinal))
                {
                    normalizedMode = expected;
                }
                else
                {
                    return (false,
                        $"Release Go mode '{rawMode}' does not match expected mode '{expected}'.",
                        string.Empty);
                }
            }
            else if (rawMode.Length == 0)
            {
                normalizedMode = ModeRecordGo;
            }
            else if (IsKnownMode(rawMode))
            {
                normalizedMode = rawMode;
            }
            else
            {
                return (false,
                    $"Unsupported release Go mode '{rawMode}'. Allowed modes: '{ModeRecordGo}', '{ModeGuidedSession}'.",
                    string.Empty);
            }

            return (true, string.Empty, normalizedMode);
        }

        /// <summary>Validates and atomically appends a record-go approval to the local JSONL audit trail.</summary>
        public ReleaseGoResult RecordOwnerGoApproval(ReleaseGoRequest request)
        {
            DateTimeOffset now = _clock().ToUniversalTime();
            (bool isValid, string error, string normalizedMode) = ValidateRequest(request, expectedMode: ModeRecordGo);
            if (!isValid)
            {
                return BuildRefusedResult(request, ModeRecordGo, error, now);
            }

            ReleaseGoApprovalRecord record = BuildApprovalRecord(request, normalizedMode, now);
            if (!TryAppendRecord(record, out string appendError))
            {
                return new ReleaseGoResult
                {
                    Ok = false,
                    Outcome = ReleaseActionOutcome.Failed,
                    ProjectKey = record.ProjectKey,
                    Version = record.Version,
                    Mode = record.Mode,
                    SessionLaunched = false,
                    AuditFilePath = _auditFilePath,
                    Message = $"Could not persist Owner Go approval: {appendError}",
                    ExecutedAtUtc = now,
                };
            }

            return new ReleaseGoResult
            {
                Ok = true,
                Outcome = ReleaseActionOutcome.Succeeded,
                ProjectKey = record.ProjectKey,
                Version = record.Version,
                Mode = record.Mode,
                SessionLaunched = false,
                AuditFilePath = _auditFilePath,
                ApprovalRecord = record,
                Message = $"Recorded Owner Go approval for {record.ProjectKey} {record.Version} (preflight PASS).",
                ExecutedAtUtc = now,
            };
        }

        /// <summary>Async wrapper for recording an audited Owner Go decision.</summary>
        public Task<ReleaseGoResult> RecordOwnerGoApprovalAsync(
            ReleaseGoRequest request,
            CancellationToken ct = default)
        {
            if (ct.IsCancellationRequested)
            {
                DateTimeOffset now = _clock().ToUniversalTime();
                return Task.FromResult(new ReleaseGoResult
                {
                    Ok = false,
                    Outcome = ReleaseActionOutcome.Cancelled,
                    ProjectKey = (request?.ProjectKey ?? string.Empty).Trim(),
                    Version = (request?.Version ?? string.Empty).Trim(),
                    Mode = ModeRecordGo,
                    AuditFilePath = _auditFilePath,
                    Message = "Owner Go approval was cancelled.",
                    ExecutedAtUtc = now,
                });
            }

            return Task.FromResult(RecordOwnerGoApproval(request));
        }

        /// <summary>
        /// Validates an Owner Go request, confirms the guided session hook is wired BEFORE writing to disk,
        /// appends a guided-session audit record, and launches the attended session with the /sza:release prompt.
        /// Never executes tag, push, or upload commands directly.
        /// </summary>
        public async Task<ReleaseGoResult> LaunchGuidedReleaseSessionAsync(
            ReleaseGoRequest request,
            ReleaseCenterNavigationHooks? navigationHooks,
            string? repoPath = null,
            CancellationToken ct = default)
        {
            DateTimeOffset now = _clock().ToUniversalTime();
            if (ct.IsCancellationRequested)
            {
                return new ReleaseGoResult
                {
                    Ok = false,
                    Outcome = ReleaseActionOutcome.Cancelled,
                    ProjectKey = (request?.ProjectKey ?? string.Empty).Trim(),
                    Version = (request?.Version ?? string.Empty).Trim(),
                    Mode = ModeGuidedSession,
                    AuditFilePath = _auditFilePath,
                    Message = "Guided release session launch was cancelled.",
                    ExecutedAtUtc = now,
                };
            }

            (bool isValid, string error, string normalizedMode) = ValidateRequest(request, expectedMode: ModeGuidedSession);
            if (!isValid)
            {
                return BuildRefusedResult(request, ModeGuidedSession, error, now);
            }

            if (navigationHooks == null || !navigationHooks.CanOpenGuidedReleaseSession)
            {
                return BuildRefusedResult(
                    request,
                    normalizedMode,
                    "Guided release session launcher is not connected.",
                    now);
            }

            ReleaseGoApprovalRecord record = BuildApprovalRecord(request, normalizedMode, now);
            string prompt = BuildGuidedReleasePrompt(record, repoPath);

            if (!TryAppendRecord(record, out string appendError))
            {
                return new ReleaseGoResult
                {
                    Ok = false,
                    Outcome = ReleaseActionOutcome.Failed,
                    ProjectKey = record.ProjectKey,
                    Version = record.Version,
                    Mode = record.Mode,
                    SessionLaunched = false,
                    AuditFilePath = _auditFilePath,
                    SessionPrompt = prompt,
                    Message = $"Could not persist guided release approval: {appendError}",
                    ExecutedAtUtc = now,
                };
            }

            var sessionRequest = new GuidedReleaseSessionRequest
            {
                ProjectKey = record.ProjectKey,
                Version = record.Version,
                RepoPath = (repoPath ?? string.Empty).Trim(),
                Channels = record.Channels,
                PreflightVerdict = record.PreflightVerdict,
                OwnerNote = record.OwnerNote,
                Prompt = prompt,
                Title = $"Release {record.ProjectKey} {record.Version}",
                ApprovalRecord = record,
            };

            ReleaseHookResult hookResult = await navigationHooks
                .OpenGuidedReleaseSessionAsync(sessionRequest, ct)
                .ConfigureAwait(false);

            bool launched = hookResult.Handled;
            ReleaseActionOutcome outcome = launched
                ? ReleaseActionOutcome.Succeeded
                : (hookResult.Rejected ? ReleaseActionOutcome.Refused : ReleaseActionOutcome.Failed);

            return new ReleaseGoResult
            {
                Ok = launched,
                Outcome = outcome,
                ProjectKey = record.ProjectKey,
                Version = record.Version,
                Mode = record.Mode,
                SessionLaunched = launched,
                AuditFilePath = _auditFilePath,
                SessionPrompt = prompt,
                ApprovalRecord = record,
                Message = launched
                    ? (string.IsNullOrWhiteSpace(hookResult.Message)
                        ? $"Recorded approval and launched guided release session for {record.ProjectKey} {record.Version}."
                        : hookResult.Message)
                    : $"Approval was recorded, but guided release session did not launch: {hookResult.Message}",
                ExecutedAtUtc = _clock().ToUniversalTime(),
            };
        }

        /// <summary>
        /// Reads recent approval records newest-first without creating files or directories.
        /// Corrupt JSONL lines emit warnings and are skipped without throwing.
        /// </summary>
        public IReadOnlyList<ReleaseGoApprovalRecord> ReadRecentApprovals(
            string? projectKey = null,
            int maxCount = DefaultRecentLimit,
            IList<string>? warnings = null)
        {
            if (maxCount <= 0)
            {
                return Array.Empty<ReleaseGoApprovalRecord>();
            }

            int clampedMax = maxCount > MaxRecentLimit ? MaxRecentLimit : maxCount;
            if (!File.Exists(_auditFilePath))
            {
                return Array.Empty<ReleaseGoApprovalRecord>();
            }

            if (!ReleaseCenterFileIo.TryReadAllTextShared(_auditFilePath, out string content, out string readErr))
            {
                warnings?.Add($"Could not read {AuditFileName}: {readErr}");
                return Array.Empty<ReleaseGoApprovalRecord>();
            }

            string filterKey = (projectKey ?? string.Empty).Trim();
            var parsed = new List<(ReleaseGoApprovalRecord Record, int LineIndex)>();
            string[] lines = content.Split('\n');
            for (int i = 0; i < lines.Length; i++)
            {
                string line = lines[i].Trim();
                if (line.Length == 0)
                {
                    continue;
                }

                if (!TryParseApprovalLine(line, i + 1, out ReleaseGoApprovalRecord? record, out string warn))
                {
                    if (warn.Length > 0)
                    {
                        warnings?.Add(warn);
                    }
                    continue;
                }

                if (record == null)
                {
                    continue;
                }

                if (filterKey.Length > 0 &&
                    !string.Equals(record.ProjectKey, filterKey, StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                parsed.Add((record, i));
            }

            if (parsed.Count == 0)
            {
                return Array.Empty<ReleaseGoApprovalRecord>();
            }

            return parsed
                .OrderByDescending(item => item.Record.ApprovedAtUtc)
                .ThenByDescending(item => item.LineIndex)
                .Take(clampedMax)
                .Select(item => item.Record)
                .ToArray();
        }

        /// <summary>Returns the newest approval record matching the given project key (and optional exact version).</summary>
        public ReleaseGoApprovalRecord? GetLatestApproval(string projectKey, string? version = null)
        {
            string trimmedProject = (projectKey ?? string.Empty).Trim();
            if (trimmedProject.Length == 0)
            {
                return null;
            }

            IReadOnlyList<ReleaseGoApprovalRecord> records = ReadRecentApprovals(trimmedProject, MaxRecentLimit);
            string trimmedVersion = (version ?? string.Empty).Trim();
            if (trimmedVersion.Length == 0)
            {
                return records.Count > 0 ? records[0] : null;
            }

            foreach (ReleaseGoApprovalRecord record in records)
            {
                if (string.Equals(record.Version, trimmedVersion, StringComparison.Ordinal))
                {
                    return record;
                }
            }

            return null;
        }

        /// <summary>Builds the attended interactive session prompt for /sza:release with confirmed release metadata.</summary>
        public static string BuildGuidedReleasePrompt(ReleaseGoApprovalRecord record, string? repoPath = null)
        {
            if (record == null)
            {
                throw new ArgumentNullException(nameof(record));
            }

            string channelsText = record.Channels.Count > 0
                ? string.Join(", ", record.Channels)
                : "declared channels";
            var sb = new StringBuilder();
            sb.Append("/sza:release ");
            sb.Append(record.ProjectKey);
            sb.Append(' ');
            sb.Append(record.Version);
            sb.AppendLine();
            sb.Append("Confirmed project: ").AppendLine(record.ProjectKey);
            sb.Append("Confirmed version: ").AppendLine(record.Version);
            sb.Append("Channels: ").AppendLine(channelsText);
            sb.Append("Preflight verdict: ").AppendLine(record.PreflightVerdict);
            sb.Append("Approved at (UTC): ").AppendLine(record.ApprovedAtUtc.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture));
            if (!string.IsNullOrWhiteSpace(repoPath))
            {
                sb.Append("Repository path: ").AppendLine(repoPath.Trim());
            }

            if (!string.IsNullOrWhiteSpace(record.OwnerNote))
            {
                sb.Append("Owner note: ").AppendLine(record.OwnerNote.Trim());
            }

            sb.Append("Run the attended release checklist for this confirmed product and version only; confirm each irreversible public step before executing it.");
            return sb.ToString();
        }

        private static bool IsKnownMode(string mode)
        {
            return string.Equals(mode, ModeRecordGo, StringComparison.Ordinal) ||
                string.Equals(mode, ModeGuidedSession, StringComparison.Ordinal);
        }

        private static bool HasControlCharacters(string value)
        {
            for (int i = 0; i < value.Length; i++)
            {
                if (value[i] < 0x20 || value[i] == 0x7F)
                {
                    return true;
                }
            }

            return false;
        }

        private static ReleaseGoApprovalRecord BuildApprovalRecord(
            ReleaseGoRequest request,
            string normalizedMode,
            DateTimeOffset approvedAtUtc)
        {
            var channels = new List<string>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (request.Channels != null)
            {
                for (int i = 0; i < request.Channels.Count; i++)
                {
                    string ch = (request.Channels[i] ?? string.Empty).Trim();
                    if (ch.Length > 0 && !HasControlCharacters(ch) && seen.Add(ch))
                    {
                        channels.Add(ch);
                    }
                }
            }

            string ownerNote = (request.OwnerNote ?? string.Empty).Trim();
            if (ownerNote.Length > MaxOwnerNoteLength)
            {
                ownerNote = ownerNote.Substring(0, MaxOwnerNoteLength);
            }

            return new ReleaseGoApprovalRecord
            {
                ProjectKey = request.ProjectKey.Trim(),
                Version = request.Version.Trim(),
                Channels = channels.ToArray(),
                PreflightVerdict = RequiredPreflightVerdict,
                Mode = normalizedMode,
                OwnerNote = ownerNote,
                ApprovedAtUtc = approvedAtUtc.ToUniversalTime(),
            };
        }

        private bool TryAppendRecord(ReleaseGoApprovalRecord record, out string error)
        {
            error = string.Empty;
            string line = SerializeApprovalLine(record);
            byte[] bytes = Utf8NoBom.GetBytes(line + "\n");

            lock (_writeGate)
            {
                string? dir = Path.GetDirectoryName(_auditFilePath);
                if (!string.IsNullOrEmpty(dir))
                {
                    try
                    {
                        Directory.CreateDirectory(dir);
                    }
                    catch (IOException ex)
                    {
                        error = ex.Message;
                        return false;
                    }
                    catch (UnauthorizedAccessException ex)
                    {
                        error = ex.Message;
                        return false;
                    }
                }

                for (int attempt = 1; attempt <= MaxAppendRetries; attempt++)
                {
                    try
                    {
                        using var stream = new FileStream(
                            _auditFilePath,
                            FileMode.Append,
                            FileAccess.Write,
                            FileShare.Read);
                        stream.Write(bytes, 0, bytes.Length);
                        stream.Flush(flushToDisk: true);
                        return true;
                    }
                    catch (IOException ex) when (attempt < MaxAppendRetries)
                    {
                        error = ex.Message;
                        Task.Delay(15 * attempt).GetAwaiter().GetResult();
                    }
                    catch (IOException ex)
                    {
                        error = ex.Message;
                        return false;
                    }
                    catch (UnauthorizedAccessException ex)
                    {
                        error = ex.Message;
                        return false;
                    }
                }
            }

            return false;
        }

        private static string SerializeApprovalLine(ReleaseGoApprovalRecord record)
        {
            using var ms = new MemoryStream();
            using (var writer = new Utf8JsonWriter(ms))
            {
                writer.WriteStartObject();
                writer.WriteString("project", record.ProjectKey);
                writer.WriteString("version", record.Version);
                writer.WriteStartArray("channels");
                for (int i = 0; i < record.Channels.Count; i++)
                {
                    writer.WriteStringValue(record.Channels[i]);
                }
                writer.WriteEndArray();
                writer.WriteString("preflightVerdict", record.PreflightVerdict);
                writer.WriteString("mode", record.Mode);
                writer.WriteString("ownerNote", record.OwnerNote);
                writer.WriteString("approvedAtUtc", record.ApprovedAtUtc.ToUniversalTime().ToString("O", CultureInfo.InvariantCulture));
                writer.WriteEndObject();
            }

            return Utf8NoBom.GetString(ms.ToArray());
        }

        private static bool TryParseApprovalLine(
            string line,
            int lineNumber,
            out ReleaseGoApprovalRecord? record,
            out string warning)
        {
            record = null;
            warning = string.Empty;

            try
            {
                using JsonDocument doc = JsonDocument.Parse(line);
                JsonElement root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    warning = $"{AuditFileName} line {lineNumber}: expected JSON object";
                    return false;
                }

                string project = ReleaseCenterFileIo.GetString(root, "project").Trim();
                string version = ReleaseCenterFileIo.GetString(root, "version").Trim();
                string preflight = ReleaseCenterFileIo.GetString(root, "preflightVerdict").Trim();
                string mode = ReleaseCenterFileIo.GetString(root, "mode").Trim();
                string ownerNote = ReleaseCenterFileIo.GetString(root, "ownerNote");
                string atText = ReleaseCenterFileIo.GetString(root, "approvedAtUtc");

                if (project.Length == 0 || version.Length == 0)
                {
                    warning = $"{AuditFileName} line {lineNumber}: missing required project or version";
                    return false;
                }

                DateTimeOffset approvedAtUtc = DateTimeOffset.MinValue;
                if (atText.Length > 0 && ReleaseCenterFileIo.TryParseTimestamp(atText, out DateTimeOffset parsedAt))
                {
                    approvedAtUtc = parsedAt.ToUniversalTime();
                }

                var channels = new List<string>();
                if (ReleaseCenterFileIo.TryGetProperty(root, "channels", out JsonElement channelsEl) &&
                    channelsEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement item in channelsEl.EnumerateArray())
                    {
                        if (item.ValueKind == JsonValueKind.String)
                        {
                            string ch = (item.GetString() ?? string.Empty).Trim();
                            if (ch.Length > 0)
                            {
                                channels.Add(ch);
                            }
                        }
                    }
                }

                record = new ReleaseGoApprovalRecord
                {
                    ProjectKey = project,
                    Version = version,
                    Channels = channels.ToArray(),
                    PreflightVerdict = preflight,
                    Mode = mode.Length > 0 ? mode : ModeRecordGo,
                    OwnerNote = ownerNote,
                    ApprovedAtUtc = approvedAtUtc,
                };
                return true;
            }
            catch (JsonException ex)
            {
                warning = $"{AuditFileName} line {lineNumber}: invalid JSON ({ex.Message})";
                return false;
            }
        }

        private ReleaseGoResult BuildRefusedResult(
            ReleaseGoRequest? request,
            string mode,
            string reason,
            DateTimeOffset now)
        {
            return new ReleaseGoResult
            {
                Ok = false,
                Outcome = ReleaseActionOutcome.Refused,
                ProjectKey = (request?.ProjectKey ?? string.Empty).Trim(),
                Version = (request?.Version ?? string.Empty).Trim(),
                Mode = mode,
                SessionLaunched = false,
                AuditFilePath = _auditFilePath,
                Message = reason,
                ExecutedAtUtc = now,
            };
        }
    }
}
