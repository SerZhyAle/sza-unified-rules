#nullable enable
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Workbench
{
    public enum TicketLineEndingStyle
    {
        Lf = 0,
        CrLf = 1,
        Mixed = 2
    }

    /// <summary>
    /// Byte-level disk fingerprint captured when a ticket spec file is loaded, used to preserve
    /// exact UTF-8 BOM / line-ending style and detect concurrent external edits before save.
    /// </summary>
    public sealed class TicketFileFingerprint
    {
        public string FilePath { get; init; } = string.Empty;
        public bool HasUtf8Bom { get; init; }
        public TicketLineEndingStyle LineEndingStyle { get; init; } = TicketLineEndingStyle.Lf;
        public long ByteLength { get; init; }
        public DateTime LastWriteTimeUtc { get; init; }
        public string Sha256Hex { get; init; } = string.Empty;

        public bool MatchesContent(TicketFileFingerprint? other)
        {
            if (other == null)
            {
                return false;
            }
            return ByteLength == other.ByteLength
                && string.Equals(Sha256Hex, other.Sha256Hex, StringComparison.OrdinalIgnoreCase);
        }

        public static TicketFileFingerprint? TryReadFromDisk(string filePath)
        {
            if (string.IsNullOrWhiteSpace(filePath))
            {
                return null;
            }

            string fullPath = Path.GetFullPath(filePath);
            if (!File.Exists(fullPath))
            {
                return null;
            }

            try
            {
                (_, TicketFileFingerprint fp) = TicketWorkbenchDocumentReader.ReadTextAndFingerprint(fullPath);
                return fp;
            }
            catch
            {
                return null;
            }
        }
    }

    public sealed class TicketHeaderMetadata
    {
        public string RepoKey { get; set; } = string.Empty;
        public string TicketId { get; set; } = string.Empty;
        public string Target => string.IsNullOrEmpty(RepoKey) ? TicketId : string.Concat(RepoKey, ":", TicketId);
        public string Title { get; set; } = string.Empty;
        public string Slug { get; set; } = string.Empty;
        public string Status { get; set; } = string.Empty;
        public string LedgerStatus { get; set; } = string.Empty;
        public string StatusNote { get; set; } = string.Empty;
        public int? Priority { get; set; }
        public int? ComplexityGrade { get; set; }
        public string ComplexityRaw { get; set; } = string.Empty;
        public DateOnly? CreatedDate { get; set; }
        public string CreatedRaw { get; set; } = string.Empty;
        public int? AgeDays { get; set; }
        public string AgeDisplay { get; set; } = string.Empty;
        public string ReleasePackage { get; set; } = string.Empty;
        public IReadOnlyList<string> FormerIds { get; set; } = Array.Empty<string>();
        public bool IsArchived { get; set; }
        public bool IsReadOnly { get; set; }
        public string ReadOnlyReason { get; set; } = string.Empty;
    }

    public sealed class TicketWorkbenchDocument
    {
        public string FilePath { get; init; } = string.Empty;
        public string RepoRoot { get; init; } = string.Empty;
        public string RawText { get; init; } = string.Empty;
        public string NormalizedText { get; init; } = string.Empty;
        public TicketFileFingerprint Fingerprint { get; init; } = new TicketFileFingerprint();
        public TicketHeaderMetadata Metadata { get; init; } = new TicketHeaderMetadata();
        public DateTimeOffset LoadedAtUtc { get; init; } = DateTimeOffset.UtcNow;
    }

    /// <summary>
    /// Non-locking shared reader (<see cref="FileShare.ReadWrite"/> | <see cref="FileShare.Delete"/>)
    /// for ticket spec files, ledger rows, profile paths, and release queue package markers.
    /// </summary>
    public static class TicketWorkbenchDocumentReader
    {
        private static readonly UTF8Encoding Utf8StrictFallback = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: false);
        private static readonly Regex FileNamePattern = new Regex(@"^(?<id>[A-Za-z][A-Za-z0-9]*-\d+|[A-Za-z]\d{4,})_(?<slug>.+?)\.md$", RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex FencePattern = new Regex(@"^\s*(`{3,}|~{3,})", RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex TitleHeadingPattern = new Regex(@"^#\s+(.+?)\s*$", RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex HeaderFieldPattern = new Regex(@"^\*\*(?<key>[^*]+):\*\*\s*(?<val>.*)$", RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex LeadingGradePattern = new Regex(@"^\s*(\d{1,3})\b", RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex IsoDatePattern = new Regex(@"^\s*(\d{4}-\d{2}-\d{2})\b", RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex QueuePackagePattern = new Regex(@"^\s*(\d+|--)\s*$", RegexOptions.CultureInvariant | RegexOptions.Compiled);

        public static TicketWorkbenchDocument Load(
            string specFilePath,
            string? repoKey = null,
            string? repoRoot = null,
            string? ticketId = null,
            DateOnly? referenceDate = null)
        {
            if (string.IsNullOrWhiteSpace(specFilePath))
            {
                throw new ArgumentException("Spec file path is required.", nameof(specFilePath));
            }

            string fullPath = Path.GetFullPath(specFilePath);
            (string rawText, TicketFileFingerprint fingerprint) = ReadTextAndFingerprint(fullPath);
            string normalizedText = NormalizeToLf(rawText);

            string resolvedRepoRoot = ResolveRepoRoot(fullPath, repoRoot);
            ProfilePaths profilePaths = ReadProfilePaths(resolvedRepoRoot);

            var metadata = new TicketHeaderMetadata
            {
                RepoKey = (repoKey ?? string.Empty).Trim()
            };

            ParseFileName(fullPath, metadata);
            if (!string.IsNullOrWhiteSpace(ticketId))
            {
                metadata.TicketId = ticketId.Trim();
            }

            ParseHeaderFields(normalizedText, metadata);

            LedgerRowData? ledgerRow = FindLedgerRow(resolvedRepoRoot, fullPath, profilePaths, metadata.TicketId);
            if (ledgerRow != null)
            {
                ApplyLedgerRow(metadata, ledgerRow);
            }

            if (string.IsNullOrWhiteSpace(metadata.ReleasePackage) && !string.IsNullOrWhiteSpace(metadata.TicketId))
            {
                string queuePath = ResolveProfilePath(resolvedRepoRoot, profilePaths.ReleaseQueue);
                metadata.ReleasePackage = FindReleasePackageInQueue(queuePath, metadata.TicketId, metadata.FormerIds);
            }

            ComputeCreatedAndAge(metadata, referenceDate ?? DateOnly.FromDateTime(DateTime.UtcNow));
            EvaluateArchivedReadOnly(fullPath, resolvedRepoRoot, profilePaths.SpecArchiveDir, metadata);

            return new TicketWorkbenchDocument
            {
                FilePath = fullPath,
                RepoRoot = resolvedRepoRoot,
                RawText = rawText,
                NormalizedText = normalizedText,
                Fingerprint = fingerprint,
                Metadata = metadata,
                LoadedAtUtc = DateTimeOffset.UtcNow
            };
        }

        public static (string RawText, TicketFileFingerprint Fingerprint) ReadTextAndFingerprint(string filePath)
        {
            if (string.IsNullOrWhiteSpace(filePath))
            {
                throw new ArgumentException("File path is required.", nameof(filePath));
            }

            string fullPath = Path.GetFullPath(filePath);
            byte[] bytes = ReadAllBytesShared(fullPath);
            bool hasBom = HasUtf8BomPrefix(bytes);
            int offset = hasBom ? 3 : 0;
            string rawText = Utf8StrictFallback.GetString(bytes, offset, bytes.Length - offset);
            TicketLineEndingStyle eolStyle = DetectLineEndingStyle(rawText);
            byte[] hash = SHA256.HashData(bytes);
            string sha256Hex = Convert.ToHexString(hash).ToLowerInvariant();
            DateTime lastWriteUtc = File.GetLastWriteTimeUtc(fullPath);

            var fp = new TicketFileFingerprint
            {
                FilePath = fullPath,
                HasUtf8Bom = hasBom,
                LineEndingStyle = eolStyle,
                ByteLength = bytes.LongLength,
                LastWriteTimeUtc = lastWriteUtc,
                Sha256Hex = sha256Hex
            };
            return (rawText, fp);
        }

        public static TicketLineEndingStyle DetectLineEndingStyle(string? text)
        {
            if (string.IsNullOrEmpty(text))
            {
                return TicketLineEndingStyle.Lf;
            }

            bool hasCrLf = false;
            bool hasBareLf = false;
            bool hasBareCr = false;

            for (int i = 0; i < text.Length; i++)
            {
                char ch = text[i];
                if (ch == '\r')
                {
                    if (i + 1 < text.Length && text[i + 1] == '\n')
                    {
                        hasCrLf = true;
                        i++;
                    }
                    else
                    {
                        hasBareCr = true;
                    }
                }
                else if (ch == '\n')
                {
                    hasBareLf = true;
                }

                if ((hasCrLf && (hasBareLf || hasBareCr)) || (hasBareLf && hasBareCr))
                {
                    return TicketLineEndingStyle.Mixed;
                }
            }

            if (hasCrLf)
            {
                return TicketLineEndingStyle.CrLf;
            }
            if (hasBareCr)
            {
                return TicketLineEndingStyle.Mixed;
            }
            return TicketLineEndingStyle.Lf;
        }

        public static string NormalizeToLf(string? text)
        {
            if (string.IsNullOrEmpty(text))
            {
                return string.Empty;
            }
            return text.Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');
        }

        private static byte[] ReadAllBytesShared(string fullPath)
        {
            using FileStream stream = new FileStream(
                fullPath,
                FileMode.Open,
                FileAccess.Read,
                FileShare.ReadWrite | FileShare.Delete);
            using var ms = new MemoryStream(stream.Length > 0 && stream.Length <= int.MaxValue ? (int)stream.Length : 0);
            stream.CopyTo(ms);
            return ms.ToArray();
        }

        private static bool HasUtf8BomPrefix(byte[] bytes)
        {
            return bytes.Length >= 3
                && bytes[0] == 0xEF
                && bytes[1] == 0xBB
                && bytes[2] == 0xBF;
        }

        private static string ResolveRepoRoot(string fullSpecPath, string? explicitRepoRoot)
        {
            if (!string.IsNullOrWhiteSpace(explicitRepoRoot))
            {
                return Path.GetFullPath(explicitRepoRoot);
            }

            string? startDir = Path.GetDirectoryName(fullSpecPath);
            if (string.IsNullOrWhiteSpace(startDir))
            {
                return string.Empty;
            }

            DirectoryInfo? current = new DirectoryInfo(startDir);
            for (int depth = 0; depth <= 6 && current != null; depth++)
            {
                string profilePath = Path.Combine(current.FullName, ".sza-profile.json");
                string gitPath = Path.Combine(current.FullName, ".git");
                if (File.Exists(profilePath) || Directory.Exists(gitPath) || File.Exists(gitPath))
                {
                    return current.FullName;
                }
                current = current.Parent;
            }

            return string.Empty;
        }

        private static ProfilePaths ReadProfilePaths(string repoRoot)
        {
            var result = new ProfilePaths();
            if (string.IsNullOrWhiteSpace(repoRoot))
            {
                return result;
            }

            string profilePath = Path.Combine(repoRoot, ".sza-profile.json");
            if (!File.Exists(profilePath))
            {
                return result;
            }

            try
            {
                string text = ReadSharedUtf8Text(profilePath);
                using JsonDocument doc = JsonDocument.Parse(text);
                if (doc.RootElement.ValueKind != JsonValueKind.Object
                    || !doc.RootElement.TryGetProperty("paths", out JsonElement pathsEl)
                    || pathsEl.ValueKind != JsonValueKind.Object)
                {
                    return result;
                }

                string journal = GetJsonString(pathsEl, "journal");
                if (!string.IsNullOrWhiteSpace(journal))
                {
                    result.Journal = journal.Trim();
                }

                string journalArchive = GetJsonString(pathsEl, "journalArchive");
                if (!string.IsNullOrWhiteSpace(journalArchive))
                {
                    result.JournalArchive = journalArchive.Trim();
                }

                string archiveDir = GetJsonString(pathsEl, "specArchiveDir");
                if (!string.IsNullOrWhiteSpace(archiveDir))
                {
                    result.SpecArchiveDir = archiveDir.Trim();
                }

                string releaseQueue = GetJsonString(pathsEl, "releaseQueue");
                if (!string.IsNullOrWhiteSpace(releaseQueue))
                {
                    result.ReleaseQueue = releaseQueue.Trim();
                }
            }
            catch
            {
                // Fail-soft on unreadable or malformed profile JSON.
            }

            return result;
        }

        private static void ParseFileName(string fullPath, TicketHeaderMetadata metadata)
        {
            string fileName = Path.GetFileName(fullPath);
            Match m = FileNamePattern.Match(fileName);
            if (m.Success)
            {
                metadata.TicketId = m.Groups["id"].Value;
                metadata.Slug = m.Groups["slug"].Value;
                return;
            }

            string stem = Path.GetFileNameWithoutExtension(fileName);
            metadata.Slug = stem;
        }

        private static void ParseHeaderFields(string normalizedText, TicketHeaderMetadata metadata)
        {
            string[] lines = normalizedText.Split('\n');
            bool inFence = false;
            string fenceMarker = string.Empty;

            foreach (string line in lines)
            {
                Match fenceMatch = FencePattern.Match(line);
                if (fenceMatch.Success)
                {
                    string marker = fenceMatch.Groups[1].Value;
                    if (!inFence)
                    {
                        inFence = true;
                        fenceMarker = marker;
                    }
                    else if (marker[0] == fenceMarker[0] && marker.Length >= fenceMarker.Length)
                    {
                        inFence = false;
                        fenceMarker = string.Empty;
                    }
                    continue;
                }

                if (inFence)
                {
                    continue;
                }

                if (line.StartsWith("## ", StringComparison.Ordinal))
                {
                    break;
                }

                if (string.IsNullOrEmpty(metadata.Title))
                {
                    Match headingMatch = TitleHeadingPattern.Match(line);
                    if (headingMatch.Success)
                    {
                        metadata.Title = headingMatch.Groups[1].Value.Trim();
                        continue;
                    }
                }

                Match fieldMatch = HeaderFieldPattern.Match(line.Trim());
                if (!fieldMatch.Success)
                {
                    continue;
                }

                string key = fieldMatch.Groups["key"].Value.Trim();
                string value = fieldMatch.Groups["val"].Value.Trim();

                if (string.Equals(key, "Status", StringComparison.OrdinalIgnoreCase))
                {
                    if (string.IsNullOrEmpty(metadata.Status))
                    {
                        metadata.Status = value;
                    }
                }
                else if (string.Equals(key, "Status note", StringComparison.OrdinalIgnoreCase))
                {
                    if (string.IsNullOrEmpty(metadata.StatusNote))
                    {
                        metadata.StatusNote = value;
                    }
                }
                else if (string.Equals(key, "Complexity", StringComparison.OrdinalIgnoreCase))
                {
                    if (string.IsNullOrEmpty(metadata.ComplexityRaw))
                    {
                        metadata.ComplexityRaw = value;
                        Match gm = LeadingGradePattern.Match(value);
                        if (gm.Success && int.TryParse(gm.Groups[1].Value, NumberStyles.Integer, CultureInfo.InvariantCulture, out int grade))
                        {
                            metadata.ComplexityGrade = grade;
                        }
                    }
                }
                else if (string.Equals(key, "Created", StringComparison.OrdinalIgnoreCase))
                {
                    if (string.IsNullOrEmpty(metadata.CreatedRaw))
                    {
                        metadata.CreatedRaw = value;
                    }
                }
            }
        }

        private static LedgerRowData? FindLedgerRow(string repoRoot, string fullSpecPath, ProfilePaths profilePaths, string ticketId)
        {
            if (string.IsNullOrWhiteSpace(repoRoot))
            {
                return null;
            }

            string normalizedSpecFull = NormalizePathForCompare(fullSpecPath);
            string[] candidates =
            {
                ResolveProfilePath(repoRoot, profilePaths.Journal),
                ResolveProfilePath(repoRoot, profilePaths.JournalArchive)
            };

            foreach (string journalPath in candidates)
            {
                if (!File.Exists(journalPath))
                {
                    continue;
                }

                string content;
                try
                {
                    content = ReadSharedUtf8Text(journalPath);
                }
                catch
                {
                    continue;
                }

                string[] lines = content.Split(new[] { "\r\n", "\n" }, StringSplitOptions.RemoveEmptyEntries);
                for (int i = 0; i < lines.Length; i++)
                {
                    string line = lines[i].Trim();
                    if (line.Length == 0 || line[0] != '{')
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

                        if (!MatchesLedgerRow(el, repoRoot, normalizedSpecFull, ticketId))
                        {
                            continue;
                        }

                        return ExtractLedgerRowData(el);
                    }
                    catch
                    {
                        // Skip malformed JSONL line.
                    }
                }
            }

            return null;
        }

        private static bool MatchesLedgerRow(JsonElement el, string repoRoot, string normalizedSpecFull, string ticketId)
        {
            string rowId = GetJsonString(el, "id");
            if (!string.IsNullOrWhiteSpace(ticketId))
            {
                if (string.Equals(rowId, ticketId, StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }

                if (el.TryGetProperty("formerIds", out JsonElement formerEl) && formerEl.ValueKind == JsonValueKind.Array)
                {
                    foreach (JsonElement item in formerEl.EnumerateArray())
                    {
                        if (item.ValueKind == JsonValueKind.String
                            && string.Equals(item.GetString(), ticketId, StringComparison.OrdinalIgnoreCase))
                        {
                            return true;
                        }
                    }
                }
            }

            string fileRel = GetJsonString(el, "file");
            if (string.IsNullOrWhiteSpace(fileRel))
            {
                fileRel = GetJsonString(el, "specFile");
            }
            if (!string.IsNullOrWhiteSpace(fileRel))
            {
                string candidateFull = Path.IsPathFullyQualified(fileRel)
                    ? fileRel
                    : Path.Combine(repoRoot, fileRel.Replace('/', Path.DirectorySeparatorChar));
                if (string.Equals(NormalizePathForCompare(candidateFull), normalizedSpecFull, StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }
            }

            return false;
        }

        private static LedgerRowData ExtractLedgerRowData(JsonElement el)
        {
            var data = new LedgerRowData
            {
                Id = GetJsonString(el, "id"),
                Title = GetJsonString(el, "title"),
                Name = GetJsonString(el, "name"),
                Status = GetJsonString(el, "status"),
                StatusNote = GetJsonString(el, "statusNote"),
                Created = GetJsonString(el, "created"),
                Package = GetJsonString(el, "package")
            };

            if (el.TryGetProperty("priority", out JsonElement prioEl)
                && prioEl.ValueKind == JsonValueKind.Number
                && prioEl.TryGetInt32(out int prio))
            {
                data.Priority = prio;
            }

            if (el.TryGetProperty("formerIds", out JsonElement formerEl) && formerEl.ValueKind == JsonValueKind.Array)
            {
                var ids = new List<string>();
                foreach (JsonElement item in formerEl.EnumerateArray())
                {
                    if (item.ValueKind == JsonValueKind.String)
                    {
                        string? val = item.GetString();
                        if (!string.IsNullOrWhiteSpace(val))
                        {
                            ids.Add(val.Trim());
                        }
                    }
                }
                data.FormerIds = ids;
            }

            if (string.IsNullOrWhiteSpace(data.Package)
                && el.TryGetProperty("plan", out JsonElement planEl)
                && planEl.ValueKind == JsonValueKind.Object)
            {
                data.Package = GetJsonString(planEl, "package");
            }

            if (string.IsNullOrWhiteSpace(data.Package)
                && el.TryGetProperty("shipments", out JsonElement shipEl)
                && shipEl.ValueKind == JsonValueKind.Array)
            {
                string lastRelease = string.Empty;
                foreach (JsonElement s in shipEl.EnumerateArray())
                {
                    if (s.ValueKind == JsonValueKind.Object)
                    {
                        string rel = GetJsonString(s, "release");
                        if (!string.IsNullOrWhiteSpace(rel))
                        {
                            lastRelease = rel.Trim();
                        }
                    }
                }
                data.Package = lastRelease;
            }

            return data;
        }

        private static void ApplyLedgerRow(TicketHeaderMetadata metadata, LedgerRowData row)
        {
            if (string.IsNullOrWhiteSpace(metadata.TicketId) && !string.IsNullOrWhiteSpace(row.Id))
            {
                metadata.TicketId = row.Id;
            }
            if (!string.IsNullOrWhiteSpace(row.Status))
            {
                metadata.LedgerStatus = row.Status;
                if (string.IsNullOrWhiteSpace(metadata.Status))
                {
                    metadata.Status = row.Status;
                }
            }
            if (row.Priority.HasValue)
            {
                metadata.Priority = row.Priority;
            }
            if (!string.IsNullOrWhiteSpace(row.Title))
            {
                metadata.Title = row.Title;
            }
            else if (string.IsNullOrWhiteSpace(metadata.Title) && !string.IsNullOrWhiteSpace(row.Name))
            {
                metadata.Title = row.Name;
            }
            if (!string.IsNullOrWhiteSpace(row.Name))
            {
                metadata.Slug = row.Name;
            }
            if (string.IsNullOrWhiteSpace(metadata.CreatedRaw) && !string.IsNullOrWhiteSpace(row.Created))
            {
                metadata.CreatedRaw = row.Created;
            }
            if (string.IsNullOrWhiteSpace(metadata.StatusNote) && !string.IsNullOrWhiteSpace(row.StatusNote))
            {
                metadata.StatusNote = row.StatusNote;
            }
            if (row.FormerIds.Count > 0)
            {
                metadata.FormerIds = row.FormerIds;
            }
            if (!string.IsNullOrWhiteSpace(row.Package))
            {
                metadata.ReleasePackage = row.Package;
            }
        }

        private static string FindReleasePackageInQueue(string releaseQueuePath, string ticketId, IReadOnlyList<string> formerIds)
        {
            if (string.IsNullOrWhiteSpace(releaseQueuePath) || !File.Exists(releaseQueuePath))
            {
                return string.Empty;
            }

            string content;
            try
            {
                content = ReadSharedUtf8Text(releaseQueuePath);
            }
            catch
            {
                return string.Empty;
            }

            var matchIds = new List<string> { ticketId };
            for (int i = 0; i < formerIds.Count; i++)
            {
                if (!string.IsNullOrWhiteSpace(formerIds[i]))
                {
                    matchIds.Add(formerIds[i]);
                }
            }

            string currentPackage = string.Empty;
            string[] lines = content.Split(new[] { "\r\n", "\n" }, StringSplitOptions.None);
            foreach (string line in lines)
            {
                Match pkgMatch = QueuePackagePattern.Match(line);
                if (pkgMatch.Success)
                {
                    currentPackage = pkgMatch.Groups[1].Value;
                    continue;
                }

                if (string.IsNullOrEmpty(currentPackage))
                {
                    continue;
                }

                string trimmed = line.TrimStart();
                if (trimmed.Length == 0 || trimmed.StartsWith("#", StringComparison.Ordinal))
                {
                    continue;
                }

                foreach (string candidateId in matchIds)
                {
                    if (StartsWithTicketIdToken(trimmed, candidateId))
                    {
                        return currentPackage;
                    }
                }
            }

            return string.Empty;
        }

        private static bool StartsWithTicketIdToken(string line, string ticketId)
        {
            if (!line.StartsWith(ticketId, StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }
            if (line.Length == ticketId.Length)
            {
                return true;
            }
            char next = line[ticketId.Length];
            return next == '_' || char.IsWhiteSpace(next);
        }

        private static void ComputeCreatedAndAge(TicketHeaderMetadata metadata, DateOnly referenceDate)
        {
            if (string.IsNullOrWhiteSpace(metadata.CreatedRaw))
            {
                return;
            }

            Match dm = IsoDatePattern.Match(metadata.CreatedRaw);
            if (!dm.Success)
            {
                return;
            }

            if (DateOnly.TryParseExact(dm.Groups[1].Value, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out DateOnly created))
            {
                metadata.CreatedDate = created;
                int days = Math.Max(0, referenceDate.DayNumber - created.DayNumber);
                metadata.AgeDays = days;
                metadata.AgeDisplay = days == 0 ? "today" : $"{days}d";
            }
        }

        private static void EvaluateArchivedReadOnly(
            string fullSpecPath,
            string repoRoot,
            string specArchiveDirRel,
            TicketHeaderMetadata metadata)
        {
            string normalizedFull = NormalizePathForCompare(fullSpecPath);
            if (normalizedFull.IndexOf("/plan/done/", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                metadata.IsArchived = true;
                metadata.IsReadOnly = true;
                metadata.ReadOnlyReason = "Ticket is archived under the DONE archive folder (read-only).";
                return;
            }

            if (!string.IsNullOrWhiteSpace(repoRoot) && !string.IsNullOrWhiteSpace(specArchiveDirRel))
            {
                string archiveFull = NormalizePathForCompare(ResolveProfilePath(repoRoot, specArchiveDirRel)).TrimEnd('/');
                if (!string.IsNullOrEmpty(archiveFull)
                    && normalizedFull.StartsWith(archiveFull + "/", StringComparison.OrdinalIgnoreCase))
                {
                    metadata.IsArchived = true;
                    metadata.IsReadOnly = true;
                    metadata.ReadOnlyReason = $"Ticket is archived under '{specArchiveDirRel}' (read-only).";
                    return;
                }
            }

            if (string.Equals(metadata.LedgerStatus, "Archived", StringComparison.OrdinalIgnoreCase)
                || string.Equals(metadata.Status, "Archived", StringComparison.OrdinalIgnoreCase))
            {
                metadata.IsArchived = true;
                metadata.IsReadOnly = true;
                metadata.ReadOnlyReason = "Ticket status is Archived (read-only).";
            }
        }

        private static string ResolveProfilePath(string repoRoot, string relativeOrFull)
        {
            if (Path.IsPathFullyQualified(relativeOrFull))
            {
                return Path.GetFullPath(relativeOrFull);
            }
            return Path.GetFullPath(Path.Combine(repoRoot, relativeOrFull.Replace('/', Path.DirectorySeparatorChar)));
        }

        private static string NormalizePathForCompare(string path)
        {
            return Path.GetFullPath(path).Replace('\\', '/');
        }

        private static string ReadSharedUtf8Text(string fullPath)
        {
            byte[] bytes = ReadAllBytesShared(fullPath);
            int offset = HasUtf8BomPrefix(bytes) ? 3 : 0;
            return Utf8StrictFallback.GetString(bytes, offset, bytes.Length - offset);
        }

        private static string GetJsonString(JsonElement obj, string propertyName)
        {
            if (obj.ValueKind != JsonValueKind.Object || !obj.TryGetProperty(propertyName, out JsonElement val))
            {
                return string.Empty;
            }
            return val.ValueKind switch
            {
                JsonValueKind.String => val.GetString() ?? string.Empty,
                JsonValueKind.Null or JsonValueKind.Undefined => string.Empty,
                _ => val.GetRawText()
            };
        }

        private sealed class ProfilePaths
        {
            public string Journal { get; set; } = Path.Combine("PLAN", "spec-catalog.jsonl");
            public string JournalArchive { get; set; } = Path.Combine("PLAN", "spec-catalog-archive.jsonl");
            public string SpecArchiveDir { get; set; } = Path.Combine("PLAN", "archive");
            public string ReleaseQueue { get; set; } = Path.Combine("PLAN", "RELEASE_QUEUE.md");
        }

        private sealed class LedgerRowData
        {
            public string Id { get; set; } = string.Empty;
            public string Title { get; set; } = string.Empty;
            public string Name { get; set; } = string.Empty;
            public string Status { get; set; } = string.Empty;
            public string StatusNote { get; set; } = string.Empty;
            public string Created { get; set; } = string.Empty;
            public string Package { get; set; } = string.Empty;
            public int? Priority { get; set; }
            public IReadOnlyList<string> FormerIds { get; set; } = Array.Empty<string>();
        }
    }
}
