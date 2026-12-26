#nullable enable
// CANONR-1054 (child 1/5 of CANONR-0942): non-locking incremental loader for runs.jsonl
// and archived runs-*.jsonl with stamp caching and byte-offset tail append.
// Zero WPF, zero UiKit, zero WinForms, zero network calls, zero file writes.
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;

namespace PQShell.Modern.Telemetry
{
    public sealed class TelemetryStoreLoadResult
    {
        public IReadOnlyList<TelemetryRunRecord> Runs { get; init; } = Array.Empty<TelemetryRunRecord>();
        public int FilesLoaded { get; init; }
        public int MalformedLinesSkipped { get; init; }
        public int FullReads { get; init; }
        public int IncrementalTailReads { get; init; }
        public int CacheHits { get; init; }
        public string CombinedStamp { get; init; } = string.Empty;
    }

    public sealed class TelemetryRunStore
    {
        private const int HeadSignatureMaxBytes = 64;
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(false);

        private sealed class CachedFileEntry
        {
            public string FullName { get; set; } = string.Empty;
            public string Stamp { get; set; } = string.Empty;
            public long CommittedOffset { get; set; }
            public int CommittedMalformedLines { get; set; }
            public int TrailingMalformedLines { get; set; }
            public byte[] HeadSignature { get; set; } = Array.Empty<byte>();
            public List<TelemetryRunRecord> CommittedRecords { get; } = new List<TelemetryRunRecord>();
            public TelemetryRunRecord? TrailingRecord { get; set; }
            public bool IsLiveFile { get; set; }
        }

        private readonly object _sync = new object();
        private readonly Dictionary<string, CachedFileEntry> _cache =
            new Dictionary<string, CachedFileEntry>(StringComparer.OrdinalIgnoreCase);

        private string _lastPortfolioRoot = string.Empty;
        private string _lastCombinedStamp = string.Empty;
        private TelemetryRunRecord[] _lastCombinedRuns = Array.Empty<TelemetryRunRecord>();
        private int _lastMalformedTotal;

        public int TotalFullReads { get; private set; }
        public int TotalIncrementalTailReads { get; private set; }
        public int TotalCacheHits { get; private set; }

        public void ClearCache()
        {
            lock (_sync)
            {
                _cache.Clear();
                _lastPortfolioRoot = string.Empty;
                _lastCombinedStamp = string.Empty;
                _lastCombinedRuns = Array.Empty<TelemetryRunRecord>();
                _lastMalformedTotal = 0;
            }
        }

        public IReadOnlyList<TelemetryRunRecord> LoadRuns(string portfolioRoot)
        {
            return Load(portfolioRoot).Runs;
        }

        public TelemetryStoreLoadResult Load(string portfolioRoot)
        {
            lock (_sync)
            {
                if (string.IsNullOrWhiteSpace(portfolioRoot) || !Directory.Exists(portfolioRoot))
                {
                    _cache.Clear();
                    _lastPortfolioRoot = portfolioRoot ?? string.Empty;
                    _lastCombinedStamp = string.Empty;
                    _lastCombinedRuns = Array.Empty<TelemetryRunRecord>();
                    _lastMalformedTotal = 0;
                    return new TelemetryStoreLoadResult();
                }

                string normalizedRoot = Path.GetFullPath(portfolioRoot);
                if (!string.Equals(_lastPortfolioRoot, normalizedRoot, StringComparison.OrdinalIgnoreCase))
                {
                    _cache.Clear();
                    _lastPortfolioRoot = normalizedRoot;
                    _lastCombinedStamp = string.Empty;
                    _lastCombinedRuns = Array.Empty<TelemetryRunRecord>();
                    _lastMalformedTotal = 0;
                }

                List<(string Path, bool IsLive)> files = DiscoverRunFiles(normalizedRoot);
                var activeKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                var stampBuilder = new StringBuilder(files.Count * 80);

                int fullReads = 0;
                int tailReads = 0;
                int cacheHits = 0;
                int malformedTotal = 0;
                bool anyFileChanged = false;

                var orderedEntries = new List<CachedFileEntry>(files.Count);
                foreach ((string path, bool isLive) in files)
                {
                    FileInfo info;
                    try
                    {
                        info = new FileInfo(path);
                        if (!info.Exists)
                        {
                            continue;
                        }
                    }
                    catch (IOException)
                    {
                        continue;
                    }
                    catch (UnauthorizedAccessException)
                    {
                        continue;
                    }

                    string fullName = info.FullName;
                    activeKeys.Add(fullName);
                    string stamp = BuildStamp(fullName, info.Length, info.LastWriteTimeUtc.Ticks);
                    stampBuilder.Append(stamp).Append(';');

                    if (_cache.TryGetValue(fullName, out CachedFileEntry? entry) &&
                        string.Equals(entry.Stamp, stamp, StringComparison.Ordinal))
                    {
                        cacheHits++;
                        TotalCacheHits++;
                        malformedTotal += entry.CommittedMalformedLines + entry.TrailingMalformedLines;
                        orderedEntries.Add(entry);
                        continue;
                    }

                    anyFileChanged = true;
                    if (entry == null)
                    {
                        entry = new CachedFileEntry
                        {
                            FullName = fullName,
                            IsLiveFile = isLive
                        };
                        _cache[fullName] = entry;
                    }

                    entry.IsLiveFile = isLive;

                    try
                    {
                        if (isLive && CanAppendIncrementally(entry, info.Length))
                        {
                            ReadIncrementalTail(entry, stamp);
                            tailReads++;
                            TotalIncrementalTailReads++;
                        }
                        else
                        {
                            ReadFullFile(entry, stamp);
                            fullReads++;
                            TotalFullReads++;
                        }
                    }
                    catch (IOException)
                    {
                        // Leave previous cached state intact if a transient I/O conflict occurred.
                        if (entry.Stamp.Length == 0)
                        {
                            entry.Stamp = stamp;
                        }
                    }
                    catch (UnauthorizedAccessException)
                    {
                        if (entry.Stamp.Length == 0)
                        {
                            entry.Stamp = stamp;
                        }
                    }

                    malformedTotal += entry.CommittedMalformedLines + entry.TrailingMalformedLines;
                    orderedEntries.Add(entry);
                }

                // Evict entries for files removed or rotated away.
                if (_cache.Count > activeKeys.Count)
                {
                    var staleKeys = new List<string>();
                    foreach (string key in _cache.Keys)
                    {
                        if (!activeKeys.Contains(key))
                        {
                            staleKeys.Add(key);
                        }
                    }

                    foreach (string key in staleKeys)
                    {
                        _cache.Remove(key);
                    }

                    anyFileChanged = true;
                }

                string combinedStamp = stampBuilder.ToString();
                if (!anyFileChanged && string.Equals(_lastCombinedStamp, combinedStamp, StringComparison.Ordinal))
                {
                    return new TelemetryStoreLoadResult
                    {
                        Runs = _lastCombinedRuns,
                        FilesLoaded = orderedEntries.Count,
                        MalformedLinesSkipped = _lastMalformedTotal,
                        FullReads = fullReads,
                        IncrementalTailReads = tailReads,
                        CacheHits = cacheHits,
                        CombinedStamp = combinedStamp
                    };
                }

                int totalCount = 0;
                foreach (CachedFileEntry entry in orderedEntries)
                {
                    totalCount += entry.CommittedRecords.Count + (entry.TrailingRecord != null ? 1 : 0);
                }

                var combined = new TelemetryRunRecord[totalCount];
                int writeIdx = 0;
                foreach (CachedFileEntry entry in orderedEntries)
                {
                    int c = entry.CommittedRecords.Count;
                    if (c > 0)
                    {
                        entry.CommittedRecords.CopyTo(combined, writeIdx);
                        writeIdx += c;
                    }

                    if (entry.TrailingRecord != null)
                    {
                        combined[writeIdx++] = entry.TrailingRecord;
                    }
                }

                _lastCombinedStamp = combinedStamp;
                _lastCombinedRuns = combined;
                _lastMalformedTotal = malformedTotal;

                return new TelemetryStoreLoadResult
                {
                    Runs = combined,
                    FilesLoaded = orderedEntries.Count,
                    MalformedLinesSkipped = malformedTotal,
                    FullReads = fullReads,
                    IncrementalTailReads = tailReads,
                    CacheHits = cacheHits,
                    CombinedStamp = combinedStamp
                };
            }
        }

        private static List<(string Path, bool IsLive)> DiscoverRunFiles(string portfolioRoot)
        {
            var result = new List<(string Path, bool IsLive)>();
            try
            {
                string[] archived = PqFileEngineBridge.ListFiles(portfolioRoot, "runs-*.jsonl");
                Array.Sort(archived, StringComparer.OrdinalIgnoreCase);
                foreach (string file in archived)
                {
                    result.Add((file, false));
                }
            }
            catch (IOException)
            {
                // Ignore unreadable directory enumeration errors cleanly.
            }
            catch (UnauthorizedAccessException)
            {
                // Ignore unreadable directory enumeration errors cleanly.
            }

            string livePath = Path.Combine(portfolioRoot, "runs.jsonl");
            if (File.Exists(livePath))
            {
                result.Add((livePath, true));
            }

            return result;
        }

        private static string BuildStamp(string fullName, long length, long lastWriteUtcTicks)
        {
            return string.Concat(
                fullName,
                "|",
                length.ToString(CultureInfo.InvariantCulture),
                "|",
                lastWriteUtcTicks.ToString(CultureInfo.InvariantCulture));
        }

        private static FileStream OpenSharedRead(string path)
        {
            return new FileStream(
                path,
                FileMode.Open,
                FileAccess.Read,
                FileShare.ReadWrite | FileShare.Delete,
                bufferSize: 65536,
                useAsync: false);
        }

        private static bool CanAppendIncrementally(CachedFileEntry entry, long currentLength)
        {
            if (entry.CommittedOffset <= 0 || currentLength < entry.CommittedOffset || entry.HeadSignature.Length == 0)
            {
                return false;
            }

            try
            {
                using FileStream stream = OpenSharedRead(entry.FullName);
                if (stream.Length < entry.HeadSignature.Length)
                {
                    return false;
                }

                byte[] currentHead = new byte[entry.HeadSignature.Length];
                int read = ReadExact(stream, currentHead, 0, currentHead.Length);
                if (read != entry.HeadSignature.Length)
                {
                    return false;
                }

                return currentHead.AsSpan().SequenceEqual(entry.HeadSignature);
            }
            catch (IOException)
            {
                return false;
            }
            catch (UnauthorizedAccessException)
            {
                return false;
            }
        }

        private static void ReadFullFile(CachedFileEntry entry, string stamp)
        {
            entry.CommittedRecords.Clear();
            entry.CommittedOffset = 0;
            entry.CommittedMalformedLines = 0;
            entry.TrailingRecord = null;
            entry.TrailingMalformedLines = 0;
            entry.HeadSignature = Array.Empty<byte>();

            using FileStream stream = OpenSharedRead(entry.FullName);
            long length = stream.Length;
            if (length <= 0)
            {
                entry.Stamp = stamp;
                return;
            }

            byte[] buffer = new byte[length];
            int totalRead = ReadExact(stream, buffer, 0, buffer.Length);
            if (totalRead <= 0)
            {
                entry.Stamp = stamp;
                return;
            }

            int sigLen = Math.Min(HeadSignatureMaxBytes, totalRead);
            byte[] sig = new byte[sigLen];
            Buffer.BlockCopy(buffer, 0, sig, 0, sigLen);
            entry.HeadSignature = sig;

            int start = 0;
            if (totalRead >= 3 && buffer[0] == 0xEF && buffer[1] == 0xBB && buffer[2] == 0xBF)
            {
                start = 3;
            }

            ParseBufferIntoEntry(entry, buffer.AsSpan(0, totalRead), start, baseFileOffset: 0);
            entry.Stamp = stamp;
        }

        private static void ReadIncrementalTail(CachedFileEntry entry, string stamp)
        {
            using FileStream stream = OpenSharedRead(entry.FullName);
            long startOffset = entry.CommittedOffset;
            long remaining = stream.Length - startOffset;
            entry.TrailingRecord = null;
            entry.TrailingMalformedLines = 0;

            if (remaining <= 0)
            {
                entry.Stamp = stamp;
                return;
            }

            stream.Seek(startOffset, SeekOrigin.Begin);
            byte[] tail = new byte[remaining];
            int totalRead = ReadExact(stream, tail, 0, tail.Length);
            if (totalRead > 0)
            {
                ParseBufferIntoEntry(entry, tail.AsSpan(0, totalRead), startIndex: 0, baseFileOffset: startOffset);
            }

            entry.Stamp = stamp;
        }

        private static int ReadExact(Stream stream, byte[] buffer, int offset, int count)
        {
            int total = 0;
            while (total < count)
            {
                int read = stream.Read(buffer, offset + total, count - total);
                if (read == 0)
                {
                    break;
                }

                total += read;
            }

            return total;
        }

        private static void ParseBufferIntoEntry(CachedFileEntry entry, ReadOnlySpan<byte> data, int startIndex, long baseFileOffset)
        {
            int pos = startIndex;
            int length = data.Length;
            long lastCommittedEnd = baseFileOffset;

            while (pos < length)
            {
                int relNewline = data.Slice(pos).IndexOf((byte)'\n');
                if (relNewline < 0)
                {
                    break;
                }

                ReadOnlySpan<byte> lineSpan = data.Slice(pos, relNewline);
                if (TryParseUtf8LineInternal(lineSpan, out TelemetryRunRecord? record, out bool wasMalformed))
                {
                    entry.CommittedRecords.Add(record!);
                }
                else if (wasMalformed)
                {
                    entry.CommittedMalformedLines++;
                }

                pos += relNewline + 1;
                lastCommittedEnd = baseFileOffset + pos;
            }

            entry.CommittedOffset = lastCommittedEnd > 0 ? lastCommittedEnd : baseFileOffset;

            if (pos < length)
            {
                ReadOnlySpan<byte> trailingSpan = data.Slice(pos);
                if (TryParseUtf8LineInternal(trailingSpan, out TelemetryRunRecord? trailingRecord, out bool trailingMalformed))
                {
                    entry.TrailingRecord = trailingRecord;
                }
                else if (trailingMalformed)
                {
                    entry.TrailingMalformedLines = 1;
                }
            }
        }

        public static bool TryParseRunLine(string line, out TelemetryRunRecord? record)
        {
            record = null;
            if (string.IsNullOrWhiteSpace(line))
            {
                return false;
            }

            byte[] bytes = Utf8NoBom.GetBytes(line);
            return TryParseRunLine(bytes.AsSpan(), out record);
        }

        public static bool TryParseRunLine(ReadOnlySpan<byte> utf8Line, out TelemetryRunRecord? record)
        {
            return TryParseUtf8LineInternal(utf8Line, out record, out _);
        }

        private static bool TryParseUtf8LineInternal(ReadOnlySpan<byte> utf8Line, out TelemetryRunRecord? record, out bool wasMalformed)
        {
            record = null;
            wasMalformed = false;

            ReadOnlySpan<byte> span = TrimAsciiWhitespaceAndBom(utf8Line);
            if (span.IsEmpty)
            {
                return false;
            }

            if (span[0] != (byte)'{')
            {
                wasMalformed = true;
                return false;
            }

            try
            {
                var reader = new Utf8JsonReader(span, isFinalBlock: true, state: default);
                if (!reader.Read() || reader.TokenType != JsonTokenType.StartObject)
                {
                    wasMalformed = true;
                    return false;
                }

                string run = string.Empty;
                string pass = string.Empty;
                string finishedAtRaw = string.Empty;
                string repo = string.Empty;
                string id = string.Empty;
                string agent = string.Empty;
                string model = string.Empty;
                string complexityRaw = string.Empty;
                string statusBefore = string.Empty;
                string statusAfter = string.Empty;
                bool moved = false;
                bool progressed = false;
                string outcome = string.Empty;
                string passKind = string.Empty;
                int exitCode = -1;
                double seconds = 0.0;
                double? minutesOpt = null;
                string canon = string.Empty;
                string plugin = string.Empty;
                string registryHash = string.Empty;
                string profileHash = string.Empty;
                TelemetryUsageTokens? usage = null;
                double? costUsd = null;

                while (reader.Read())
                {
                    if (reader.TokenType == JsonTokenType.EndObject)
                    {
                        break;
                    }

                    if (reader.TokenType != JsonTokenType.PropertyName)
                    {
                        continue;
                    }

                    string propName = reader.GetString() ?? string.Empty;
                    if (!reader.Read())
                    {
                        wasMalformed = true;
                        return false;
                    }

                    if (string.Equals(propName, "run", StringComparison.OrdinalIgnoreCase))
                    {
                        run = ReadScalarAsString(ref reader);
                    }
                    else if (string.Equals(propName, "pass", StringComparison.OrdinalIgnoreCase))
                    {
                        pass = ReadScalarAsString(ref reader);
                    }
                    else if (string.Equals(propName, "finishedAt", StringComparison.OrdinalIgnoreCase))
                    {
                        finishedAtRaw = ReadScalarAsString(ref reader);
                    }
                    else if (string.Equals(propName, "repo", StringComparison.OrdinalIgnoreCase))
                    {
                        repo = ReadScalarAsString(ref reader);
                    }
                    else if (string.Equals(propName, "id", StringComparison.OrdinalIgnoreCase))
                    {
                        id = ReadScalarAsString(ref reader);
                    }
                    else if (string.Equals(propName, "agent", StringComparison.OrdinalIgnoreCase))
                    {
                        agent = ReadScalarAsString(ref reader);
                    }
                    else if (string.Equals(propName, "model", StringComparison.OrdinalIgnoreCase))
                    {
                        model = ReadScalarAsString(ref reader);
                    }
                    else if (string.Equals(propName, "complexity", StringComparison.OrdinalIgnoreCase))
                    {
                        complexityRaw = ReadScalarAsString(ref reader);
                    }
                    else if (string.Equals(propName, "statusBefore", StringComparison.OrdinalIgnoreCase))
                    {
                        statusBefore = ReadScalarAsString(ref reader);
                    }
                    else if (string.Equals(propName, "statusAfter", StringComparison.OrdinalIgnoreCase))
                    {
                        statusAfter = ReadScalarAsString(ref reader);
                    }
                    else if (string.Equals(propName, "moved", StringComparison.OrdinalIgnoreCase))
                    {
                        moved = ReadBool(ref reader);
                    }
                    else if (string.Equals(propName, "progressed", StringComparison.OrdinalIgnoreCase))
                    {
                        progressed = ReadBool(ref reader);
                    }
                    else if (string.Equals(propName, "outcome", StringComparison.OrdinalIgnoreCase))
                    {
                        outcome = ReadScalarAsString(ref reader);
                    }
                    else if (string.Equals(propName, "passKind", StringComparison.OrdinalIgnoreCase))
                    {
                        passKind = ReadScalarAsString(ref reader);
                    }
                    else if (string.Equals(propName, "exitCode", StringComparison.OrdinalIgnoreCase))
                    {
                        exitCode = ReadInt(ref reader, -1);
                    }
                    else if (string.Equals(propName, "seconds", StringComparison.OrdinalIgnoreCase))
                    {
                        seconds = ReadDouble(ref reader) ?? 0.0;
                    }
                    else if (string.Equals(propName, "minutes", StringComparison.OrdinalIgnoreCase))
                    {
                        minutesOpt = ReadDouble(ref reader);
                    }
                    else if (string.Equals(propName, "canon", StringComparison.OrdinalIgnoreCase))
                    {
                        canon = ReadScalarAsString(ref reader);
                    }
                    else if (string.Equals(propName, "plugin", StringComparison.OrdinalIgnoreCase))
                    {
                        plugin = ReadScalarAsString(ref reader);
                    }
                    else if (string.Equals(propName, "registryHash", StringComparison.OrdinalIgnoreCase))
                    {
                        registryHash = ReadScalarAsString(ref reader);
                    }
                    else if (string.Equals(propName, "profileHash", StringComparison.OrdinalIgnoreCase))
                    {
                        profileHash = ReadScalarAsString(ref reader);
                    }
                    else if (string.Equals(propName, "usage", StringComparison.OrdinalIgnoreCase))
                    {
                        usage = ReadUsageObject(ref reader);
                    }
                    else if (string.Equals(propName, "costUsd", StringComparison.OrdinalIgnoreCase))
                    {
                        costUsd = ReadDouble(ref reader);
                    }
                    else
                    {
                        SkipValue(ref reader);
                    }
                }

                // Ensure trailing non-whitespace tokens are not silently accepted.
                if (reader.BytesConsumed < span.Length)
                {
                    ReadOnlySpan<byte> rest = TrimAsciiWhitespaceAndBom(span.Slice((int)reader.BytesConsumed));
                    if (!rest.IsEmpty)
                    {
                        wasMalformed = true;
                        return false;
                    }
                }

                DateTimeOffset finishedAt = default;
                bool hasFinishedAt = !string.IsNullOrWhiteSpace(finishedAtRaw) &&
                                     DateTimeOffset.TryParse(
                                         finishedAtRaw.Trim(),
                                         CultureInfo.InvariantCulture,
                                         DateTimeStyles.AssumeLocal,
                                         out finishedAt);

                double resolvedMinutes = minutesOpt ?? Math.Round(seconds / 60.0, 2);

                record = new TelemetryRunRecord
                {
                    Run = run,
                    Pass = pass,
                    FinishedAt = finishedAt,
                    HasFinishedAt = hasFinishedAt,
                    FinishedAtRaw = finishedAtRaw,
                    Repo = repo,
                    Id = id,
                    Agent = agent,
                    Model = model,
                    ComplexityRaw = complexityRaw,
                    ComplexityGrade = TelemetryComplexity.ParseGrade(complexityRaw),
                    StatusBefore = statusBefore,
                    StatusAfter = statusAfter,
                    Moved = moved,
                    Progressed = progressed,
                    Outcome = outcome,
                    PassKind = passKind,
                    ExitCode = exitCode,
                    Seconds = seconds,
                    Minutes = resolvedMinutes,
                    Canon = canon,
                    Plugin = plugin,
                    RegistryHash = registryHash,
                    ProfileHash = profileHash,
                    Usage = usage,
                    CostUsd = costUsd
                };
                return true;
            }
            catch (JsonException)
            {
                wasMalformed = true;
                return false;
            }
        }

        private static ReadOnlySpan<byte> TrimAsciiWhitespaceAndBom(ReadOnlySpan<byte> span)
        {
            if (span.Length >= 3 && span[0] == 0xEF && span[1] == 0xBB && span[2] == 0xBF)
            {
                span = span.Slice(3);
            }

            int start = 0;
            while (start < span.Length && IsAsciiWhitespace(span[start]))
            {
                start++;
            }

            int end = span.Length;
            while (end > start && IsAsciiWhitespace(span[end - 1]))
            {
                end--;
            }

            return span.Slice(start, end - start);
        }

        private static bool IsAsciiWhitespace(byte b)
        {
            return b == (byte)' ' || b == (byte)'\t' || b == (byte)'\r' || b == (byte)'\n';
        }

        private static void SkipValue(ref Utf8JsonReader reader)
        {
            if (reader.TokenType == JsonTokenType.StartObject || reader.TokenType == JsonTokenType.StartArray)
            {
                reader.Skip();
            }
        }

        private static string ReadScalarAsString(ref Utf8JsonReader reader)
        {
            switch (reader.TokenType)
            {
                case JsonTokenType.String:
                    return reader.GetString() ?? string.Empty;
                case JsonTokenType.Number:
                    return reader.ValueSpan.Length > 0 ? Utf8NoBom.GetString(reader.ValueSpan) : string.Empty;
                case JsonTokenType.True:
                    return "true";
                case JsonTokenType.False:
                    return "false";
                case JsonTokenType.Null:
                    return string.Empty;
                default:
                    SkipValue(ref reader);
                    return string.Empty;
            }
        }

        private static bool ReadBool(ref Utf8JsonReader reader)
        {
            switch (reader.TokenType)
            {
                case JsonTokenType.True:
                    return true;
                case JsonTokenType.False:
                    return false;
                case JsonTokenType.String:
                    return bool.TryParse(reader.GetString(), out bool parsed) && parsed;
                case JsonTokenType.Number:
                    return reader.TryGetInt64(out long n) && n != 0;
                default:
                    SkipValue(ref reader);
                    return false;
            }
        }

        private static int ReadInt(ref Utf8JsonReader reader, int defaultValue)
        {
            switch (reader.TokenType)
            {
                case JsonTokenType.Number:
                    if (reader.TryGetInt32(out int i))
                    {
                        return i;
                    }
                    if (reader.TryGetDouble(out double d) && !double.IsNaN(d) && !double.IsInfinity(d))
                    {
                        return (int)Math.Truncate(d);
                    }
                    return defaultValue;
                case JsonTokenType.String:
                    return int.TryParse(reader.GetString(), NumberStyles.Integer, CultureInfo.InvariantCulture, out int parsed)
                        ? parsed
                        : defaultValue;
                default:
                    SkipValue(ref reader);
                    return defaultValue;
            }
        }

        private static long ReadLong(ref Utf8JsonReader reader)
        {
            switch (reader.TokenType)
            {
                case JsonTokenType.Number:
                    if (reader.TryGetInt64(out long l))
                    {
                        return l;
                    }
                    if (reader.TryGetDouble(out double d) && !double.IsNaN(d) && !double.IsInfinity(d))
                    {
                        return (long)Math.Truncate(d);
                    }
                    return 0;
                case JsonTokenType.String:
                    return long.TryParse(reader.GetString(), NumberStyles.Integer, CultureInfo.InvariantCulture, out long parsed)
                        ? parsed
                        : 0;
                default:
                    SkipValue(ref reader);
                    return 0;
            }
        }

        private static double? ReadDouble(ref Utf8JsonReader reader)
        {
            switch (reader.TokenType)
            {
                case JsonTokenType.Number:
                    if (reader.TryGetDouble(out double d) && !double.IsNaN(d) && !double.IsInfinity(d))
                    {
                        return d;
                    }
                    return null;
                case JsonTokenType.String:
                    if (double.TryParse(reader.GetString(), NumberStyles.Float, CultureInfo.InvariantCulture, out double parsed) &&
                        !double.IsNaN(parsed) &&
                        !double.IsInfinity(parsed))
                    {
                        return parsed;
                    }
                    return null;
                default:
                    SkipValue(ref reader);
                    return null;
            }
        }

        private static TelemetryUsageTokens? ReadUsageObject(ref Utf8JsonReader reader)
        {
            if (reader.TokenType == JsonTokenType.Null)
            {
                return null;
            }

            if (reader.TokenType != JsonTokenType.StartObject)
            {
                SkipValue(ref reader);
                return null;
            }

            long input = 0;
            long output = 0;
            long cacheRead = 0;
            long cacheWrite = 0;
            bool complete = false;
            string model = string.Empty;

            while (reader.Read())
            {
                if (reader.TokenType == JsonTokenType.EndObject)
                {
                    break;
                }

                if (reader.TokenType != JsonTokenType.PropertyName)
                {
                    continue;
                }

                string propName = reader.GetString() ?? string.Empty;
                if (!reader.Read())
                {
                    throw new JsonException("Truncated usage object.");
                }

                if (string.Equals(propName, "input", StringComparison.OrdinalIgnoreCase))
                {
                    input = ReadLong(ref reader);
                }
                else if (string.Equals(propName, "output", StringComparison.OrdinalIgnoreCase))
                {
                    output = ReadLong(ref reader);
                }
                else if (string.Equals(propName, "cacheRead", StringComparison.OrdinalIgnoreCase))
                {
                    cacheRead = ReadLong(ref reader);
                }
                else if (string.Equals(propName, "cacheWrite", StringComparison.OrdinalIgnoreCase))
                {
                    cacheWrite = ReadLong(ref reader);
                }
                else if (string.Equals(propName, "complete", StringComparison.OrdinalIgnoreCase))
                {
                    complete = ReadBool(ref reader);
                }
                else if (string.Equals(propName, "model", StringComparison.OrdinalIgnoreCase))
                {
                    model = ReadScalarAsString(ref reader);
                }
                else
                {
                    SkipValue(ref reader);
                }
            }

            return new TelemetryUsageTokens
            {
                Input = input,
                Output = output,
                CacheRead = cacheRead,
                CacheWrite = cacheWrite,
                Complete = complete,
                Model = model
            };
        }
    }
}
