#nullable enable
// CANONR-1463: per-project ticket counts for the Dashboard, read straight from each project's ledger.
// 'pq inbox' answers the same question in tens of seconds, which a screen refreshed every 4 s cannot
// afford; here an unchanged ledger costs one file stamp. Pure .NET, no UI types.
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using PQShell.Modern.Data;

namespace PQShell.Modern.Dashboard
{
    public sealed class DashboardProjectMetrics
    {
        public static DashboardProjectMetrics Empty { get; } = new DashboardProjectMetrics();

        /// <summary>False when the project has no readable ledger: the counts are unknown, not zero.</summary>
        public bool HasLedger { get; init; }
        public string Release { get; init; } = string.Empty;
        public int Questions { get; init; }
        public int ManualTests { get; init; }
        public int External { get; init; }
        public int Blocked { get; init; }
        public int ToVerify { get; init; }

        public string FormatCount(int count)
        {
            if (!HasLedger)
            {
                return "-";
            }
            return count > 0 ? count.ToString(System.Globalization.CultureInfo.InvariantCulture) : string.Empty;
        }
    }

    /// <summary>
    /// Counts tickets by status per project. Thread-safe; every file is parsed again only after its
    /// size or write time changed.
    /// </summary>
    public sealed class DashboardProjectMetricsReader
    {
        private const string DefaultJournal = "PLAN/spec-catalog.jsonl";
        private const string DefaultReleaseQueue = "PLAN/RELEASE_QUEUE.md";

        private static readonly Regex ReleaseRegex = new Regex(
            @"current-next-release\s*:\s*(\d+)",
            RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.Compiled);

        private readonly object _sync = new object();
        private readonly Dictionary<string, (long Length, DateTime WriteUtc, object Value)> _cache =
            new Dictionary<string, (long, DateTime, object)>(StringComparer.OrdinalIgnoreCase);

        /// <summary>Files parsed since creation; lets a test prove that an unchanged file is not read again.</summary>
        public int ParsedFileCount { get; private set; }

        public IReadOnlyDictionary<string, DashboardProjectMetrics> Read(IReadOnlyList<PortfolioRepoItem>? repos)
        {
            var result = new Dictionary<string, DashboardProjectMetrics>(StringComparer.Ordinal);
            if (repos == null)
            {
                return result;
            }
            lock (_sync)
            {
                foreach (PortfolioRepoItem repo in repos)
                {
                    if (!string.IsNullOrWhiteSpace(repo.Key))
                    {
                        result[repo.Key] = ReadRepo(repo.Path);
                    }
                }
            }
            return result;
        }

        private DashboardProjectMetrics ReadRepo(string? repoPath)
        {
            if (string.IsNullOrWhiteSpace(repoPath))
            {
                return DashboardProjectMetrics.Empty;
            }

            (string journal, string releaseQueue) = ReadCached(
                Path.Combine(repoPath, ".sza-profile.json"),
                ParseProfilePaths,
                (DefaultJournal, DefaultReleaseQueue));
            Dictionary<string, int>? counts = ReadCached<Dictionary<string, int>?>(
                Resolve(repoPath, journal),
                CountStatuses,
                null);
            string release = ReadCached(Resolve(repoPath, releaseQueue), ParseRelease, string.Empty);

            if (counts == null)
            {
                return new DashboardProjectMetrics { Release = release };
            }
            return new DashboardProjectMetrics
            {
                HasLedger = true,
                Release = release,
                Questions = Count(counts, "BlockQuestions"),
                ManualTests = Count(counts, "BlockNeedUserTest"),
                External = Count(counts, "BlockExternal"),
                Blocked = Count(counts, "BlockByOtherTask"),
                ToVerify = Count(counts, "Implemented")
            };
        }

        private T ReadCached<T>(string path, Func<string, T> parse, T missing)
        {
            try
            {
                var info = new FileInfo(path);
                if (!info.Exists)
                {
                    _cache.Remove(path);
                    return missing;
                }
                long length = info.Length;
                DateTime writeUtc = info.LastWriteTimeUtc;
                if (_cache.TryGetValue(path, out (long Length, DateTime WriteUtc, object Value) hit)
                    && hit.Length == length
                    && hit.WriteUtc == writeUtc)
                {
                    return (T)hit.Value;
                }

                T value = parse(ReadSharedText(path));
                ParsedFileCount++;
                if (value != null)
                {
                    _cache[path] = (length, writeUtc, value);
                }
                return value;
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException || ex is NotSupportedException)
            {
                // A ledger being rewritten right now keeps its last good numbers.
                return _cache.TryGetValue(path, out (long Length, DateTime WriteUtc, object Value) last)
                    ? (T)last.Value
                    : missing;
            }
        }

        private static (string Journal, string ReleaseQueue) ParseProfilePaths(string json)
        {
            string journal = DefaultJournal;
            string releaseQueue = DefaultReleaseQueue;
            try
            {
                using JsonDocument doc = JsonDocument.Parse(json);
                if (doc.RootElement.ValueKind == JsonValueKind.Object
                    && doc.RootElement.TryGetProperty("paths", out JsonElement paths)
                    && paths.ValueKind == JsonValueKind.Object)
                {
                    journal = GetText(paths, "journal", journal);
                    releaseQueue = GetText(paths, "releaseQueue", releaseQueue);
                }
            }
            catch (JsonException)
            {
                // A broken profile falls back to the default paths.
            }
            return (journal, releaseQueue);
        }

        private static Dictionary<string, int> CountStatuses(string text)
        {
            // The ledger may hold several lines for one ticket; the last one is its state.
            var statusById = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            using var reader = new StringReader(text);
            string? line;
            while ((line = reader.ReadLine()) != null)
            {
                if (string.IsNullOrWhiteSpace(line))
                {
                    continue;
                }
                try
                {
                    using JsonDocument doc = JsonDocument.Parse(line);
                    if (doc.RootElement.ValueKind != JsonValueKind.Object)
                    {
                        continue;
                    }
                    string id = GetText(doc.RootElement, "id", string.Empty);
                    if (id.Length > 0)
                    {
                        statusById[id] = GetText(doc.RootElement, "status", string.Empty);
                    }
                }
                catch (JsonException)
                {
                    // A half-written last line is picked up by the next read.
                }
            }

            var counts = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            foreach (string status in statusById.Values)
            {
                counts[status] = Count(counts, status) + 1;
            }
            return counts;
        }

        private static string ParseRelease(string text)
        {
            Match match = ReleaseRegex.Match(text);
            return match.Success ? match.Groups[1].Value : string.Empty;
        }

        private static int Count(Dictionary<string, int> counts, string status)
        {
            return counts.TryGetValue(status, out int value) ? value : 0;
        }

        private static string Resolve(string repoPath, string relativeOrAbsolute)
        {
            return Path.Combine(repoPath, relativeOrAbsolute.Replace('/', Path.DirectorySeparatorChar));
        }

        private static string GetText(JsonElement element, string name, string fallback)
        {
            if (element.TryGetProperty(name, out JsonElement value) && value.ValueKind == JsonValueKind.String)
            {
                string text = value.GetString() ?? string.Empty;
                return string.IsNullOrWhiteSpace(text) ? fallback : text;
            }
            return fallback;
        }

        private static string ReadSharedText(string path)
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(stream, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
            return reader.ReadToEnd();
        }
    }
}
