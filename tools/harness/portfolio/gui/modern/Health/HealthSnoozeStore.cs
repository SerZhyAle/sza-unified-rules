#nullable enable
// CANONR-1038 (child 2/5 of CANONR-0939): lightweight local view-only snooze persistence
// in %USERPROFILE%\.sza\portfolio\health-hub-snooze.json.
// Never mutates canonical nightly/daily-watch/outreach files and provides no permanent silencing API.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading;

namespace PQShell.Modern.Health
{
    /// <summary>One view-only snooze entry expiring at the next local calendar midnight.</summary>
    public sealed class HealthSnoozeEntry
    {
        public string DedupKey { get; init; } = string.Empty;
        public DateTimeOffset SnoozedAtLocal { get; init; }
        public DateTimeOffset ExpiresAtLocal { get; init; }

        public bool IsActiveAt(DateTimeOffset now) => now < ExpiresAtLocal;
    }

    /// <summary>Immutable snapshot of active local view-only snoozes.</summary>
    public sealed class HealthSnoozeState
    {
        public static readonly HealthSnoozeState Empty = new HealthSnoozeState();

        public int SchemaVersion { get; init; } = HealthSnoozeStore.CurrentSchemaVersion;
        public DateTimeOffset? UpdatedAtLocal { get; init; }
        public IReadOnlyDictionary<string, HealthSnoozeEntry> Entries { get; init; } =
            new Dictionary<string, HealthSnoozeEntry>(StringComparer.OrdinalIgnoreCase);
        public bool RecoveredFromCorruption { get; init; }
        public string RecoveryDiagnostic { get; init; } = string.Empty;

        public bool IsSnoozed(string? dedupKey, DateTimeOffset now)
        {
            return TryGetActiveEntry(dedupKey, now, out _);
        }

        public bool TryGetActiveEntry(string? dedupKey, DateTimeOffset now, out HealthSnoozeEntry? entry)
        {
            entry = null;
            if (string.IsNullOrWhiteSpace(dedupKey) || Entries.Count == 0)
            {
                return false;
            }

            if (Entries.TryGetValue(dedupKey.Trim(), out HealthSnoozeEntry? candidate) &&
                candidate != null &&
                candidate.IsActiveAt(now))
            {
                entry = candidate;
                return true;
            }

            return false;
        }

        public IReadOnlyList<HealthSnoozeEntry> GetActiveEntries(DateTimeOffset now)
        {
            if (Entries.Count == 0)
            {
                return Array.Empty<HealthSnoozeEntry>();
            }

            var active = new List<HealthSnoozeEntry>();
            foreach (HealthSnoozeEntry entry in Entries.Values)
            {
                if (entry != null && entry.IsActiveAt(now))
                {
                    active.Add(entry);
                }
            }

            return active
                .OrderBy(e => e.ExpiresAtLocal)
                .ThenBy(e => e.DedupKey, StringComparer.OrdinalIgnoreCase)
                .ToArray();
        }

        public DateTimeOffset? GetNextExpiry(DateTimeOffset now)
        {
            DateTimeOffset? min = null;
            foreach (HealthSnoozeEntry entry in Entries.Values)
            {
                if (entry == null || !entry.IsActiveAt(now))
                {
                    continue;
                }

                if (!min.HasValue || entry.ExpiresAtLocal < min.Value)
                {
                    min = entry.ExpiresAtLocal;
                }
            }

            return min;
        }
    }

    /// <summary>
    /// Atomic local view-only store for "Snooze until tomorrow" alert filters.
    /// Zero permanent-mute APIs; enforces a 26-hour DST-safe ceiling even on tampered files.
    /// </summary>
    public sealed class HealthSnoozeStore
    {
        public const string FileName = "health-hub-snooze.json";
        public const int CurrentSchemaVersion = 1;
        public const double MaxSnoozeDurationHours = 26.0;

        private const int MoveRetryCount = 3;
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);
        private static readonly JsonWriterOptions IndentedWriterOptions = new JsonWriterOptions { Indented = true };

        private readonly object gate = new object();

        public HealthSnoozeStore(string? portfolioRoot = null)
        {
            string resolvedPath = GetStorePath(portfolioRoot);
            if (!string.Equals(Path.GetFileName(resolvedPath), FileName, StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidOperationException("Health snooze store path must target " + FileName + ".");
            }

            StorePath = resolvedPath;
        }

        public string StorePath { get; }

        public static string ResolveDefaultPortfolioRoot()
        {
            string? envRoot = Environment.GetEnvironmentVariable("SZA_PORTFOLIO_ROOT");
            if (!string.IsNullOrWhiteSpace(envRoot))
            {
                return Path.GetFullPath(envRoot);
            }

            string userProfile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            return Path.Combine(userProfile, ".sza", "portfolio");
        }

        public static string GetStorePath(string? portfolioRoot = null)
        {
            string root = string.IsNullOrWhiteSpace(portfolioRoot)
                ? ResolveDefaultPortfolioRoot()
                : Path.GetFullPath(portfolioRoot);
            return Path.Combine(root, FileName);
        }

        public static DateTimeOffset ComputeNextLocalMidnight(DateTimeOffset now)
        {
            DateTime nextDate = DateTime.SpecifyKind(now.Date.AddDays(1), DateTimeKind.Unspecified);
            TimeZoneInfo localTz = TimeZoneInfo.Local;
            TimeSpan currentLocalOffset = localTz.GetUtcOffset(now);

            if (now.Offset == currentLocalOffset)
            {
                DateTime candidate = nextDate;
                if (localTz.IsInvalidTime(candidate))
                {
                    candidate = candidate.AddHours(1);
                }

                TimeSpan nextOffset = localTz.GetUtcOffset(candidate);
                return new DateTimeOffset(candidate, nextOffset);
            }

            return new DateTimeOffset(nextDate, now.Offset);
        }

        public HealthSnoozeState Load(DateTimeOffset? now = null)
        {
            DateTimeOffset evaluatedAt = now ?? DateTimeOffset.Now;
            lock (gate)
            {
                LoadedDocument loaded = ReadDocumentLocked();
                return BuildActiveState(loaded, evaluatedAt);
            }
        }

        public HealthSnoozeState SnoozeUntilTomorrow(string dedupKey, DateTimeOffset? now = null)
        {
            if (string.IsNullOrWhiteSpace(dedupKey))
            {
                throw new ArgumentException("Snooze dedupKey cannot be empty.", nameof(dedupKey));
            }

            string trimmedKey = dedupKey.Trim();
            DateTimeOffset evaluatedAt = now ?? DateTimeOffset.Now;
            DateTimeOffset expiresAt = ComputeNextLocalMidnight(evaluatedAt);

            lock (gate)
            {
                LoadedDocument loaded = ReadDocumentLocked();
                var nextEntries = FilterActiveEntries(loaded.Entries, evaluatedAt);
                nextEntries[trimmedKey] = new HealthSnoozeEntry
                {
                    DedupKey = trimmedKey,
                    SnoozedAtLocal = evaluatedAt,
                    ExpiresAtLocal = expiresAt,
                };

                WriteDocumentAtomicLocked(nextEntries, evaluatedAt);

                return new HealthSnoozeState
                {
                    SchemaVersion = CurrentSchemaVersion,
                    UpdatedAtLocal = evaluatedAt,
                    Entries = nextEntries,
                    RecoveredFromCorruption = loaded.RecoveredFromCorruption,
                    RecoveryDiagnostic = loaded.RecoveryDiagnostic,
                };
            }
        }

        public HealthSnoozeState Unsnooze(string dedupKey, DateTimeOffset? now = null)
        {
            if (string.IsNullOrWhiteSpace(dedupKey))
            {
                return Load(now);
            }

            string trimmedKey = dedupKey.Trim();
            DateTimeOffset evaluatedAt = now ?? DateTimeOffset.Now;

            lock (gate)
            {
                LoadedDocument loaded = ReadDocumentLocked();
                var nextEntries = FilterActiveEntries(loaded.Entries, evaluatedAt);
                bool removedRequested = nextEntries.Remove(trimmedKey);
                bool prunedOther = nextEntries.Count != loaded.Entries.Count && !removedRequested
                    || (removedRequested && nextEntries.Count != loaded.Entries.Count - 1);
                bool changed = removedRequested || prunedOther || loaded.DroppedInvalidEntry;

                if (changed || loaded.RecoveredFromCorruption)
                {
                    WriteDocumentAtomicLocked(nextEntries, evaluatedAt);
                    return new HealthSnoozeState
                    {
                        SchemaVersion = CurrentSchemaVersion,
                        UpdatedAtLocal = evaluatedAt,
                        Entries = nextEntries,
                        RecoveredFromCorruption = loaded.RecoveredFromCorruption,
                        RecoveryDiagnostic = loaded.RecoveryDiagnostic,
                    };
                }

                return new HealthSnoozeState
                {
                    SchemaVersion = CurrentSchemaVersion,
                    UpdatedAtLocal = loaded.UpdatedAtLocal,
                    Entries = nextEntries,
                    RecoveredFromCorruption = false,
                };
            }
        }

        public HealthSnoozeState PruneExpiredAndResolved(IEnumerable<string>? activeKeys, DateTimeOffset? now = null)
        {
            DateTimeOffset evaluatedAt = now ?? DateTimeOffset.Now;
            HashSet<string>? activeSet = null;
            if (activeKeys != null)
            {
                activeSet = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                foreach (string key in activeKeys)
                {
                    if (!string.IsNullOrWhiteSpace(key))
                    {
                        activeSet.Add(key.Trim());
                    }
                }
            }

            lock (gate)
            {
                if (!File.Exists(StorePath))
                {
                    return HealthSnoozeState.Empty;
                }

                LoadedDocument loaded = ReadDocumentLocked();
                var retained = new Dictionary<string, HealthSnoozeEntry>(StringComparer.OrdinalIgnoreCase);
                foreach (KeyValuePair<string, HealthSnoozeEntry> pair in loaded.Entries)
                {
                    HealthSnoozeEntry entry = pair.Value;
                    if (!entry.IsActiveAt(evaluatedAt))
                    {
                        continue;
                    }

                    if (activeSet != null && !activeSet.Contains(entry.DedupKey))
                    {
                        continue;
                    }

                    retained[entry.DedupKey] = entry;
                }

                bool changed = retained.Count != loaded.Entries.Count || loaded.DroppedInvalidEntry;
                if (changed || loaded.RecoveredFromCorruption)
                {
                    WriteDocumentAtomicLocked(retained, evaluatedAt);
                    return new HealthSnoozeState
                    {
                        SchemaVersion = CurrentSchemaVersion,
                        UpdatedAtLocal = evaluatedAt,
                        Entries = retained,
                        RecoveredFromCorruption = loaded.RecoveredFromCorruption,
                        RecoveryDiagnostic = loaded.RecoveryDiagnostic,
                    };
                }

                return new HealthSnoozeState
                {
                    SchemaVersion = CurrentSchemaVersion,
                    UpdatedAtLocal = loaded.UpdatedAtLocal,
                    Entries = retained,
                    RecoveredFromCorruption = false,
                };
            }
        }

        private static HealthSnoozeState BuildActiveState(LoadedDocument loaded, DateTimeOffset now)
        {
            if (!loaded.FileExists && !loaded.RecoveredFromCorruption)
            {
                return HealthSnoozeState.Empty;
            }

            var active = FilterActiveEntries(loaded.Entries, now);
            return new HealthSnoozeState
            {
                SchemaVersion = CurrentSchemaVersion,
                UpdatedAtLocal = loaded.UpdatedAtLocal,
                Entries = active,
                RecoveredFromCorruption = loaded.RecoveredFromCorruption,
                RecoveryDiagnostic = loaded.RecoveryDiagnostic,
            };
        }

        private static Dictionary<string, HealthSnoozeEntry> FilterActiveEntries(
            Dictionary<string, HealthSnoozeEntry> source,
            DateTimeOffset now)
        {
            var active = new Dictionary<string, HealthSnoozeEntry>(StringComparer.OrdinalIgnoreCase);
            foreach (KeyValuePair<string, HealthSnoozeEntry> pair in source)
            {
                if (pair.Value.IsActiveAt(now))
                {
                    active[pair.Value.DedupKey] = pair.Value;
                }
            }

            return active;
        }

        private LoadedDocument ReadDocumentLocked()
        {
            if (!File.Exists(StorePath))
            {
                return new LoadedDocument(fileExists: false);
            }

            string raw;
            try
            {
                raw = HealthFileIo.ReadAllTextShared(StorePath);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                return LoadedDocument.Corrupt(ex.Message);
            }

            if (string.IsNullOrWhiteSpace(raw))
            {
                return LoadedDocument.Corrupt("snooze store file is empty");
            }

            JsonDocument doc;
            try
            {
                doc = JsonDocument.Parse(raw);
            }
            catch (JsonException ex)
            {
                return LoadedDocument.Corrupt(ex.Message);
            }

            using (doc)
            {
                if (doc.RootElement.ValueKind != JsonValueKind.Object)
                {
                    return LoadedDocument.Corrupt("snooze store root must be a JSON object");
                }

                var result = new LoadedDocument(fileExists: true);
                string rawUpdated = HealthFileIo.GetString(doc.RootElement, "updatedAtLocal");
                if (HealthFileIo.TryParseTimestamp(rawUpdated, out DateTimeOffset updatedAt))
                {
                    result.UpdatedAtLocal = updatedAt;
                }

                if (!HealthFileIo.TryGetProperty(doc.RootElement, "entries", out JsonElement entriesEl))
                {
                    return LoadedDocument.Corrupt("snooze store is missing 'entries' object");
                }

                if (entriesEl.ValueKind != JsonValueKind.Object)
                {
                    return LoadedDocument.Corrupt("snooze store 'entries' must be a JSON object");
                }

                foreach (JsonProperty prop in entriesEl.EnumerateObject())
                {
                    string key = prop.Name.Trim();
                    if (key.Length == 0 || prop.Value.ValueKind != JsonValueKind.Object)
                    {
                        result.DroppedInvalidEntry = true;
                        continue;
                    }

                    string rawSnoozed = HealthFileIo.GetString(prop.Value, "snoozedAtLocal");
                    string rawExpires = HealthFileIo.GetString(prop.Value, "expiresAtLocal");
                    if (!HealthFileIo.TryParseTimestamp(rawSnoozed, out DateTimeOffset snoozedAt) ||
                        !HealthFileIo.TryParseTimestamp(rawExpires, out DateTimeOffset expiresAt))
                    {
                        result.DroppedInvalidEntry = true;
                        continue;
                    }

                    // Anti-permanent-silencing guard (Section 4): reject inverted or over-long durations.
                    double durationHours = (expiresAt - snoozedAt).TotalHours;
                    if (expiresAt <= snoozedAt || durationHours > MaxSnoozeDurationHours)
                    {
                        result.DroppedInvalidEntry = true;
                        continue;
                    }

                    result.Entries[key] = new HealthSnoozeEntry
                    {
                        DedupKey = key,
                        SnoozedAtLocal = snoozedAt,
                        ExpiresAtLocal = expiresAt,
                    };
                }

                return result;
            }
        }

        private void WriteDocumentAtomicLocked(Dictionary<string, HealthSnoozeEntry> entries, DateTimeOffset updatedAtLocal)
        {
            string? dir = Path.GetDirectoryName(StorePath);
            if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir))
            {
                Directory.CreateDirectory(dir);
            }

            string json = SerializeDocument(entries, updatedAtLocal);
            string tempPath = string.Concat(StorePath, ".", Guid.NewGuid().ToString("N"), ".tmp");
            try
            {
                File.WriteAllText(tempPath, json, Utf8NoBom);
                MoveWithRetry(tempPath, StorePath);
            }
            finally
            {
                TryDeleteTemp(tempPath);
            }
        }

        private static string SerializeDocument(Dictionary<string, HealthSnoozeEntry> entries, DateTimeOffset updatedAtLocal)
        {
            using (var ms = new MemoryStream())
            {
                using (var writer = new Utf8JsonWriter(ms, IndentedWriterOptions))
                {
                    writer.WriteStartObject();
                    writer.WriteNumber("schemaVersion", CurrentSchemaVersion);
                    writer.WriteString("updatedAtLocal", updatedAtLocal.ToString("o", CultureInfo.InvariantCulture));
                    writer.WriteStartObject("entries");

                    foreach (HealthSnoozeEntry entry in entries.Values.OrderBy(e => e.DedupKey, StringComparer.OrdinalIgnoreCase))
                    {
                        writer.WriteStartObject(entry.DedupKey);
                        writer.WriteString("snoozedAtLocal", entry.SnoozedAtLocal.ToString("o", CultureInfo.InvariantCulture));
                        writer.WriteString("expiresAtLocal", entry.ExpiresAtLocal.ToString("o", CultureInfo.InvariantCulture));
                        writer.WriteEndObject();
                    }

                    writer.WriteEndObject();
                    writer.WriteEndObject();
                }

                return Utf8NoBom.GetString(ms.ToArray());
            }
        }

        private static void MoveWithRetry(string tempPath, string destinationPath)
        {
            for (int attempt = 1; ; attempt++)
            {
                try
                {
                    File.Move(tempPath, destinationPath, overwrite: true);
                    return;
                }
                catch (IOException) when (attempt < MoveRetryCount)
                {
                    Thread.Sleep(15 * attempt);
                }
                catch (UnauthorizedAccessException) when (attempt < MoveRetryCount)
                {
                    Thread.Sleep(15 * attempt);
                }
            }
        }

        private static void TryDeleteTemp(string tempPath)
        {
            try
            {
                if (File.Exists(tempPath))
                {
                    File.Delete(tempPath);
                }
            }
            catch (IOException)
            {
                // Best-effort cleanup of orphaned temp file.
            }
            catch (UnauthorizedAccessException)
            {
                // Best-effort cleanup of orphaned temp file.
            }
        }

        private sealed class LoadedDocument
        {
            public LoadedDocument(bool fileExists)
            {
                FileExists = fileExists;
            }

            public bool FileExists { get; }
            public DateTimeOffset? UpdatedAtLocal { get; set; }
            public Dictionary<string, HealthSnoozeEntry> Entries { get; } =
                new Dictionary<string, HealthSnoozeEntry>(StringComparer.OrdinalIgnoreCase);
            public bool DroppedInvalidEntry { get; set; }
            public bool RecoveredFromCorruption { get; private set; }
            public string RecoveryDiagnostic { get; private set; } = string.Empty;

            public static LoadedDocument Corrupt(string diagnostic)
            {
                return new LoadedDocument(fileExists: true)
                {
                    RecoveredFromCorruption = true,
                    RecoveryDiagnostic = string.IsNullOrWhiteSpace(diagnostic) ? "corrupt snooze file" : diagnostic.Trim(),
                };
            }
        }
    }
}
