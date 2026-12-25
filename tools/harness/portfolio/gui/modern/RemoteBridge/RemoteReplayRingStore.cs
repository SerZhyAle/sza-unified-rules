#nullable enable
// CANONR-1018 (child 1/6 of CANONR-0943): the replay ring of REMOTE-CONTROL rule 12, kept on disk so a restart cannot reopen it.
// A request is remembered per controller with the answer given, until its own issuedAt + ttlSeconds + 300 seconds has passed
// by this PC's clock, the moment from which the time check refuses it anyway. Pure file I/O, no network.
using System;
using System.Collections.Generic;
using System.IO;
using System.Text.Json;

namespace PQShell.Modern.RemoteBridge
{
    public enum RemoteReplayVerdict
    {
        Fresh,
        Duplicate,
        Expired,
        FromFuture,
    }

    public sealed class RemoteReplayEntry
    {
        public string ControllerId { get; set; } = "";
        public string RequestId { get; set; } = "";
        public DateTimeOffset IssuedAtUtc { get; set; } = DateTimeOffset.MinValue;
        public int TtlSeconds { get; set; }
        public DateTimeOffset ExpiresAtUtc { get; set; } = DateTimeOffset.MinValue;
        public DateTimeOffset HandledAtUtc { get; set; } = DateTimeOffset.MinValue;
        public RemoteCommandResult Result { get; set; } = new RemoteCommandResult();
    }

    public sealed class RemoteReplayCheck
    {
        public RemoteReplayVerdict Verdict { get; set; } = RemoteReplayVerdict.Fresh;
        /// <summary>The stored answer, set when the verdict is Duplicate: the request is answered again, never run again.</summary>
        public RemoteCommandResult? StoredResult { get; set; }
    }

    public sealed class RemoteReplayRingStore
    {
        public const string FileName = "remote-replay-ring.jsonl";
        public const int ClockSkewSeconds = 300;
        public const int MaxTtlSeconds = 86400;

        private readonly object gate = new object();
        private readonly string path;
        private readonly Func<DateTimeOffset> clock;
        private readonly Dictionary<string, RemoteReplayEntry> entries = new Dictionary<string, RemoteReplayEntry>(StringComparer.Ordinal);

        public RemoteReplayRingStore(string portfolioRoot, Func<DateTimeOffset>? clock = null)
        {
            if (string.IsNullOrWhiteSpace(portfolioRoot)) throw new ArgumentException("portfolioRoot is required", nameof(portfolioRoot));
            path = Path.Combine(portfolioRoot, FileName);
            this.clock = clock ?? (() => DateTimeOffset.UtcNow);
            lock (gate)
            {
                LoadUnlocked();
            }
        }

        public string FilePath { get { return path; } }

        public int Count
        {
            get
            {
                lock (gate)
                {
                    return entries.Count;
                }
            }
        }

        /// <summary>The last moment a request still counts: issuedAt plus its ttl plus the 300-second clock allowance.</summary>
        public static DateTimeOffset WindowEnd(DateTimeOffset issuedAtUtc, int ttlSeconds)
        {
            int ttl = Math.Min(Math.Max(ttlSeconds, 0), MaxTtlSeconds);
            return issuedAtUtc.AddSeconds((double)ttl + ClockSkewSeconds);
        }

        public RemoteReplayCheck Check(string controllerId, string requestId, DateTimeOffset issuedAtUtc, int ttlSeconds)
        {
            lock (gate)
            {
                DateTimeOffset now = clock();
                RemoteReplayEntry? seen;
                if (entries.TryGetValue(KeyOf(controllerId, requestId), out seen) && seen.ExpiresAtUtc >= now)
                {
                    return new RemoteReplayCheck { Verdict = RemoteReplayVerdict.Duplicate, StoredResult = seen.Result };
                }
                if (ttlSeconds <= 0 || WindowEnd(issuedAtUtc, ttlSeconds) < now)
                {
                    return new RemoteReplayCheck { Verdict = RemoteReplayVerdict.Expired };
                }
                if (issuedAtUtc > now.AddSeconds(ClockSkewSeconds))
                {
                    return new RemoteReplayCheck { Verdict = RemoteReplayVerdict.FromFuture };
                }
                return new RemoteReplayCheck { Verdict = RemoteReplayVerdict.Fresh };
            }
        }

        /// <summary>Remembers a handled request and its answer, on disk before it returns. A repeated key keeps its first answer.</summary>
        public void Record(string controllerId, string requestId, DateTimeOffset issuedAtUtc, int ttlSeconds, RemoteCommandResult result)
        {
            if (result == null) throw new ArgumentNullException(nameof(result));
            lock (gate)
            {
                string key = KeyOf(controllerId, requestId);
                if (entries.ContainsKey(key)) return;
                var entry = new RemoteReplayEntry
                {
                    ControllerId = controllerId,
                    RequestId = requestId,
                    IssuedAtUtc = issuedAtUtc,
                    TtlSeconds = ttlSeconds,
                    ExpiresAtUtc = WindowEnd(issuedAtUtc, ttlSeconds),
                    HandledAtUtc = clock(),
                    Result = result,
                };
                RemoteFileIo.AppendLine(path, JsonSerializer.Serialize(entry, RemoteJson.Options));
                entries[key] = entry;
            }
        }

        /// <summary>Forgets what the time check refuses anyway and rewrites the file without it.</summary>
        public int Prune()
        {
            lock (gate)
            {
                return PruneUnlocked(false);
            }
        }

        private void LoadUnlocked()
        {
            if (!File.Exists(path)) return;
            bool dirty = false;
            string text;
            try
            {
                text = RemoteFileIo.ReadAllTextShared(path);
            }
            catch (IOException)
            {
                return;
            }
            foreach (string raw in text.Split('\n'))
            {
                string line = raw.Trim();
                if (line.Length == 0) continue;
                RemoteReplayEntry? entry = null;
                try
                {
                    entry = JsonSerializer.Deserialize<RemoteReplayEntry>(line, RemoteJson.Options);
                }
                catch (JsonException)
                {
                    entry = null;
                }
                if (entry == null || string.IsNullOrEmpty(entry.RequestId)) { dirty = true; continue; }
                entries[KeyOf(entry.ControllerId, entry.RequestId)] = entry;
            }
            PruneUnlocked(dirty);
        }

        private int PruneUnlocked(bool forceRewrite)
        {
            DateTimeOffset now = clock();
            var stale = new List<string>();
            foreach (KeyValuePair<string, RemoteReplayEntry> pair in entries)
            {
                if (pair.Value.ExpiresAtUtc < now) stale.Add(pair.Key);
            }
            foreach (string key in stale) entries.Remove(key);
            if (stale.Count > 0 || forceRewrite)
            {
                var lines = new List<string>();
                foreach (RemoteReplayEntry entry in entries.Values) lines.Add(JsonSerializer.Serialize(entry, RemoteJson.Options));
                RemoteFileIo.WriteAllTextAtomic(path, lines.Count == 0 ? "" : string.Join("\n", lines) + "\n");
            }
            return stale.Count;
        }

        private static string KeyOf(string controllerId, string requestId)
        {
            return (controllerId ?? "") + "\n" + (requestId ?? "");
        }
    }
}
