#nullable enable
// CANONR-1083 (child 1/5 of CANONR-0938): pure-.NET read-only DTOs and shared I/O helpers
// for the PQShell Release Preparation and Build Delivery Command Center.
// Zero WPF, zero network/sockets, zero process launches, zero file writes.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace PQShell.Modern.Releases
{
    public enum ReleaseChannelState
    {
        None,
        Live,
        InReview,
        Superseded,
        Withdrawn,
        Blocked,
        Unverified,
        Error,
    }

    public enum ReleaseMatrixSortMode
    {
        Rank,
        BacklogOverdueFirst,
        ProjectKey,
    }

    /// <summary>One version lifecycle event from a channel history fold.</summary>
    public sealed class ReleaseVersionEvent
    {
        public string Version { get; init; } = string.Empty;
        public string State { get; init; } = string.Empty;
        public string At { get; init; } = string.Empty;
        public string Source { get; init; } = string.Empty;
        public string Ref { get; init; } = string.Empty;
        public string Url { get; init; } = string.Empty;
        public string Note { get; init; } = string.Empty;
        public string Track { get; init; } = string.Empty;
    }

    /// <summary>Folded state and metadata for one declared (or history-preserved) release channel.</summary>
    public sealed class ReleaseChannelEntry
    {
        public string Key { get; init; } = string.Empty;
        public string Channel { get; init; } = string.Empty;
        public string Kind { get; init; } = string.Empty;
        public string Package { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public ReleaseChannelState State { get; init; } = ReleaseChannelState.None;
        public string RawStatus { get; init; } = "none";
        public string LiveVersion { get; init; } = string.Empty;
        public string LiveAt { get; init; } = string.Empty;
        public IReadOnlyList<ReleaseVersionEvent> InFlight { get; init; } = Array.Empty<ReleaseVersionEvent>();
        public IReadOnlyList<ReleaseVersionEvent> Superseded { get; init; } = Array.Empty<ReleaseVersionEvent>();
        public int LegacyApiCount { get; init; }
        public string ProbeResult { get; init; } = string.Empty;
        public string ProbeDetail { get; init; } = string.Empty;
        public string PlayManualConfirmCommand { get; init; } = string.Empty;
        public bool RequiresOwnerConfirm { get; init; }
    }

    /// <summary>An open ticket blocking or staged for the current release preparation cycle.</summary>
    public sealed class ReleasePrepBlockerItem
    {
        public string Id { get; init; } = string.Empty;
        public string Status { get; init; } = string.Empty;
        public string Title { get; init; } = string.Empty;
        public string Stage { get; init; } = string.Empty;
    }

    /// <summary>Passive release-preparation checklist parsed from release-prep.json, RELEASE_QUEUE.md, and spec-catalog.jsonl.</summary>
    public sealed class ReleasePrepChecklist
    {
        public static readonly IReadOnlyList<string> ValidPhases = new[]
        {
            "runs",
            "fixes",
            "window-freeze",
            "docs",
            "gate",
        };

        public static readonly IReadOnlySet<string> FreezePhases = new HashSet<string>(
            new[] { "window-freeze", "docs", "gate" },
            StringComparer.Ordinal);

        public bool Exists { get; init; }
        public bool Valid { get; init; } = true;
        public bool Open { get; init; }
        public string Phase { get; init; } = string.Empty;
        public bool FreezeActive { get; init; }
        public string Note { get; init; } = string.Empty;
        public string OpenedAt { get; init; } = string.Empty;
        public string UpdatedAt { get; init; } = string.Empty;
        public string Warning { get; init; } = string.Empty;
        public int HeldReleasePrepCount { get; init; }
        public int HeldAfterReleaseCount { get; init; }
        public IReadOnlyList<string> HeldReleasePrepIds { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> HeldAfterReleaseIds { get; init; } = Array.Empty<string>();
        public IReadOnlyList<ReleasePrepBlockerItem> OpenPreReleaseBlockers { get; init; } = Array.Empty<ReleasePrepBlockerItem>();
        public int ReleaseReadyTicketCount { get; init; }
    }

    /// <summary>Last private phone delivery metadata read passively from SZA_DELIVERY_ROOT/&lt;key&gt;/LATEST and .sha256 sidecars.</summary>
    public sealed class ReleaseDeliverySummary
    {
        public bool Available { get; init; }
        public string Version { get; init; } = string.Empty;
        public DateTimeOffset? DeliveredAt { get; init; }
        public IReadOnlyList<string> ArtifactNames { get; init; } = Array.Empty<string>();
        public IReadOnlyDictionary<string, string> Sha256ByArtifact { get; init; } =
            new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        public string DeliveryDir { get; init; } = string.Empty;
        public string LatestPointerPath { get; init; } = string.Empty;
        public string ErrorText { get; init; } = string.Empty;
    }

    /// <summary>One project row in the 8-column release matrix with backlog, prep checklist, and delivery metadata.</summary>
    public sealed class ReleaseProjectMatrixRow
    {
        public static readonly IReadOnlyList<string> MatrixColumns = new[]
        {
            "github",
            "winget",
            "msstore",
            "play",
            "chrome",
            "edge",
            "vscode",
            "other",
        };

        private static readonly HashSet<string> NamedChannelColumns = new HashSet<string>(
            new[] { "github", "winget", "msstore", "play", "chrome", "edge", "vscode" },
            StringComparer.OrdinalIgnoreCase);

        public string Key { get; init; } = string.Empty;
        public string Path { get; init; } = string.Empty;
        public long Rank { get; init; } = 100;
        public string Dir { get; init; } = string.Empty;
        public bool HasLedger { get; init; }
        public string ErrorText { get; init; } = string.Empty;
        public string CurrentRelease { get; init; } = string.Empty;
        public string LastBuild { get; init; } = string.Empty;
        public string LastBuildAt { get; init; } = string.Empty;
        public string LastBuildKind { get; init; } = string.Empty;
        public string BuildsTip { get; init; } = string.Empty;
        public IReadOnlyList<string> UnpublishedBuilds { get; init; } = Array.Empty<string>();
        public IReadOnlyList<string> Warnings { get; init; } = Array.Empty<string>();

        /// <summary>Count of Implemented tickets updated at or after the newest build minute; null when unavailable so missing data never renders as zero.</summary>
        public int? ClosedWithoutBuildCount { get; init; }
        public string ClosedWithoutBuildReason { get; init; } = string.Empty;
        public bool IsBacklogOverdue { get; init; }
        public IReadOnlyDictionary<string, IReadOnlyList<ReleaseChannelEntry>> ChannelsByColumn { get; init; } =
            CreateEmptyColumnMap();
        public ReleasePrepChecklist PrepChecklist { get; init; } = new ReleasePrepChecklist();
        public ReleaseDeliverySummary LastDelivery { get; init; } = new ReleaseDeliverySummary();

        public string StatusLabel
        {
            get
            {
                if (!string.IsNullOrEmpty(ErrorText))
                {
                    return "error";
                }
                if (!HasLedger)
                {
                    return "no ledger";
                }
                return "ok";
            }
        }

        public static string ResolveMatrixColumn(string? kind)
        {
            if (string.IsNullOrWhiteSpace(kind))
            {
                return "other";
            }

            string normalized = kind.Trim().ToLowerInvariant();
            return NamedChannelColumns.Contains(normalized) ? normalized : "other";
        }

        public static IReadOnlyDictionary<string, IReadOnlyList<ReleaseChannelEntry>> CreateEmptyColumnMap()
        {
            var map = new Dictionary<string, IReadOnlyList<ReleaseChannelEntry>>(MatrixColumns.Count, StringComparer.Ordinal);
            foreach (string column in MatrixColumns)
            {
                map[column] = Array.Empty<ReleaseChannelEntry>();
            }
            return map;
        }
    }

    /// <summary>Aggregate read-only snapshot of all project release rows, overdue threshold, and scheduled watch timestamp.</summary>
    public sealed class ReleaseCenterSnapshot
    {
        public const int DefaultOverdueThreshold = 10;
        public const int MinOverdueThreshold = 1;
        public const int MaxOverdueThreshold = 500;

        public DateTimeOffset CapturedAtUtc { get; init; } = DateTimeOffset.UtcNow;
        public bool Probed { get; init; }
        public int OverdueThreshold { get; init; } = DefaultOverdueThreshold;
        public DateTimeOffset? LastDailyWatchAt { get; init; }
        public IReadOnlyList<ReleaseProjectMatrixRow> Repos { get; init; } = Array.Empty<ReleaseProjectMatrixRow>();
        public IReadOnlyList<string> Warnings { get; init; } = Array.Empty<string>();

        public static int ClampOverdueThreshold(int threshold)
        {
            if (threshold < MinOverdueThreshold)
            {
                return MinOverdueThreshold;
            }
            if (threshold > MaxOverdueThreshold)
            {
                return MaxOverdueThreshold;
            }
            return threshold;
        }

        public IReadOnlyList<ReleaseProjectMatrixRow> SortRepos(ReleaseMatrixSortMode mode)
        {
            if (Repos.Count <= 1)
            {
                return Repos;
            }

            return mode switch
            {
                ReleaseMatrixSortMode.BacklogOverdueFirst => Repos
                    .OrderByDescending(r => r.IsBacklogOverdue)
                    .ThenByDescending(r => r.ClosedWithoutBuildCount ?? -1)
                    .ThenBy(r => r.Rank)
                    .ThenBy(r => r.Key, StringComparer.OrdinalIgnoreCase)
                    .ToArray(),
                ReleaseMatrixSortMode.ProjectKey => Repos
                    .OrderBy(r => r.Key, StringComparer.OrdinalIgnoreCase)
                    .ToArray(),
                _ => Repos
                    .OrderBy(r => r.Rank)
                    .ThenBy(r => r.Key, StringComparer.OrdinalIgnoreCase)
                    .ToArray(),
            };
        }
    }

    /// <summary>Pure read-only, non-locking file, timestamp, version, and JSON helpers for Release Center readers.</summary>
    public static class ReleaseCenterFileIo
    {
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(false);
        private static readonly Regex UnixSecondsPattern = new Regex(@"^\d{9,11}$", RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex LeadingVPattern = new Regex(@"^[vV](?=\d)", RegexOptions.CultureInvariant | RegexOptions.Compiled);
        private static readonly Regex DottedNumericPattern = new Regex(@"^\d+(\.\d+)*$", RegexOptions.CultureInvariant | RegexOptions.Compiled);

        public static string ReadAllTextShared(string path)
        {
            using (var stream = new FileStream(
                path,
                FileMode.Open,
                FileAccess.Read,
                FileShare.ReadWrite | FileShare.Delete))
            using (var reader = new StreamReader(stream, Utf8NoBom, detectEncodingFromByteOrderMarks: true))
            {
                return reader.ReadToEnd();
            }
        }

        public static bool TryReadAllTextShared(string path, out string text, out string error)
        {
            text = string.Empty;
            error = string.Empty;
            if (string.IsNullOrWhiteSpace(path))
            {
                error = "empty path";
                return false;
            }

            try
            {
                text = ReadAllTextShared(path);
                return true;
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

        public static DateTimeOffset? TryGetLastWriteTimeUtc(string path)
        {
            if (string.IsNullOrWhiteSpace(path) || !File.Exists(path))
            {
                return null;
            }

            try
            {
                return new DateTimeOffset(File.GetLastWriteTimeUtc(path), TimeSpan.Zero);
            }
            catch (IOException)
            {
                return null;
            }
            catch (UnauthorizedAccessException)
            {
                return null;
            }
        }

        public static bool TryParseTimestamp(string? text, out DateTimeOffset result)
        {
            result = default;
            if (string.IsNullOrWhiteSpace(text))
            {
                return false;
            }

            string trimmed = text.Trim();
            if (UnixSecondsPattern.IsMatch(trimmed) &&
                long.TryParse(trimmed, NumberStyles.None, CultureInfo.InvariantCulture, out long seconds))
            {
                try
                {
                    result = DateTimeOffset.FromUnixTimeSeconds(seconds);
                    return true;
                }
                catch (ArgumentOutOfRangeException)
                {
                    return false;
                }
            }

            return DateTimeOffset.TryParse(
                trimmed,
                CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeLocal,
                out result);
        }

        public static string FormatDay(string? text)
        {
            if (string.IsNullOrWhiteSpace(text))
            {
                return string.Empty;
            }

            if (TryParseTimestamp(text, out DateTimeOffset parsed))
            {
                return parsed.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            }

            return text.Trim();
        }

        /// <summary>Matches ConvertTo-RlVersionCore in tools/harness/releases/_lib.ps1 without BigInteger dependency.</summary>
        public static string NormalizeVersionCore(string? version)
        {
            if (string.IsNullOrWhiteSpace(version))
            {
                return string.Empty;
            }

            string token = version.Trim();
            if (LeadingVPattern.IsMatch(token))
            {
                token = token.Substring(1);
            }

            int splitIdx = token.IndexOfAny(new[] { ' ', '\t', '(' });
            if (splitIdx >= 0)
            {
                token = token.Substring(0, splitIdx);
            }

            if (!DottedNumericPattern.IsMatch(token))
            {
                return token;
            }

            string[] rawParts = token.Split('.');
            var parts = new List<string>(rawParts.Length);
            foreach (string rawPart in rawParts)
            {
                string trimmedPart = rawPart.TrimStart('0');
                parts.Add(trimmedPart.Length == 0 ? "0" : trimmedPart);
            }

            while (parts.Count > 1 && string.Equals(parts[parts.Count - 1], "0", StringComparison.Ordinal))
            {
                parts.RemoveAt(parts.Count - 1);
            }

            return string.Join(".", parts);
        }

        public static bool VersionsMatch(string? a, string? b)
        {
            if (string.IsNullOrWhiteSpace(a) || string.IsNullOrWhiteSpace(b))
            {
                return false;
            }

            return string.Equals(NormalizeVersionCore(a), NormalizeVersionCore(b), StringComparison.Ordinal);
        }

        public static string ToRepoRelativePath(string repoRoot, string fullPath)
        {
            if (string.IsNullOrWhiteSpace(fullPath))
            {
                return string.Empty;
            }

            if (string.IsNullOrWhiteSpace(repoRoot))
            {
                return Path.GetFileName(fullPath);
            }

            try
            {
                string resolvedRoot = Path.GetFullPath(repoRoot)
                    .TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)
                    + Path.DirectorySeparatorChar;
                string resolvedFull = Path.IsPathRooted(fullPath)
                    ? Path.GetFullPath(fullPath)
                    : Path.GetFullPath(Path.Combine(repoRoot, fullPath));

                if (resolvedFull.StartsWith(resolvedRoot, StringComparison.OrdinalIgnoreCase))
                {
                    return resolvedFull.Substring(resolvedRoot.Length).Replace('\\', '/');
                }

                return Path.GetFileName(resolvedFull);
            }
            catch (ArgumentException)
            {
                return Path.GetFileName(fullPath);
            }
            catch (NotSupportedException)
            {
                return Path.GetFileName(fullPath);
            }
            catch (PathTooLongException)
            {
                return Path.GetFileName(fullPath);
            }
        }

        public static bool TryGetProperty(JsonElement obj, string name, out JsonElement value)
        {
            value = default;
            if (obj.ValueKind != JsonValueKind.Object)
            {
                return false;
            }

            if (obj.TryGetProperty(name, out value))
            {
                return true;
            }

            foreach (JsonProperty prop in obj.EnumerateObject())
            {
                if (string.Equals(prop.Name, name, StringComparison.OrdinalIgnoreCase))
                {
                    value = prop.Value;
                    return true;
                }
            }

            return false;
        }

        public static string GetString(JsonElement obj, string name)
        {
            if (!TryGetProperty(obj, name, out JsonElement value))
            {
                return string.Empty;
            }

            return value.ValueKind switch
            {
                JsonValueKind.String => value.GetString() ?? string.Empty,
                JsonValueKind.Number => value.GetRawText(),
                JsonValueKind.True => "true",
                JsonValueKind.False => "false",
                _ => string.Empty,
            };
        }

        public static bool GetBool(JsonElement obj, string name, bool defaultValue = false)
        {
            if (!TryGetProperty(obj, name, out JsonElement value))
            {
                return defaultValue;
            }

            return value.ValueKind switch
            {
                JsonValueKind.True => true,
                JsonValueKind.False => false,
                JsonValueKind.Number => value.TryGetInt64(out long num) ? num != 0 : defaultValue,
                JsonValueKind.String => bool.TryParse(value.GetString(), out bool parsed) ? parsed : defaultValue,
                _ => defaultValue,
            };
        }

        public static int GetInt(JsonElement obj, string name, int defaultValue = 0)
        {
            if (!TryGetProperty(obj, name, out JsonElement value))
            {
                return defaultValue;
            }

            if (value.ValueKind == JsonValueKind.Number && value.TryGetInt32(out int num))
            {
                return num;
            }

            if (value.ValueKind == JsonValueKind.Number && value.TryGetDouble(out double dbl))
            {
                return (int)Math.Truncate(dbl);
            }

            if (value.ValueKind == JsonValueKind.String &&
                int.TryParse(value.GetString(), NumberStyles.Integer, CultureInfo.InvariantCulture, out int parsed))
            {
                return parsed;
            }

            return defaultValue;
        }

        public static long GetLong(JsonElement obj, string name, long defaultValue = 0)
        {
            if (!TryGetProperty(obj, name, out JsonElement value))
            {
                return defaultValue;
            }

            if (value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out long num))
            {
                return num;
            }

            if (value.ValueKind == JsonValueKind.Number && value.TryGetDouble(out double dbl))
            {
                return (long)Math.Truncate(dbl);
            }

            if (value.ValueKind == JsonValueKind.String &&
                long.TryParse(value.GetString(), NumberStyles.Integer, CultureInfo.InvariantCulture, out long parsed))
            {
                return parsed;
            }

            return defaultValue;
        }
    }
}
