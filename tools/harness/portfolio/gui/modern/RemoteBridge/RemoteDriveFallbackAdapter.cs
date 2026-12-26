#nullable enable
// CANONR-1020 (child 3/6 of CANONR-0943): read-only coexistence status provider for the existing
// DEVICE-EXCHANGE 1.32/1.33 Drive TICKET inbox spool (watch-inbox.ps1 / drain-inbox.ps1).
// Never writes, creates, moves, or deletes any file or directory.
using System;
using PQShell.Modern.Engine;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;

namespace PQShell.Modern.RemoteBridge
{
    public sealed class DriveOfflineQueueStatus
    {
        public bool Available { get; set; }
        public string InboxRoot { get; set; } = "";
        public bool WatcherRunning { get; set; }
        public int NewCount { get; set; }
        public int NewReadyCount { get; set; }
        public int NewIncompleteCount { get; set; }
        public int ProcessingCount { get; set; }
        public int DoneCount { get; set; }
        public int FailedCount { get; set; }
        public int FiledWaitingDrainCount { get; set; }
        public int StaleCount { get; set; }
        public long? OldestPendingAgeSeconds { get; set; }
        public string? OldestPendingPacketId { get; set; }
        public DateTimeOffset? LastDrainUpdatedUtc { get; set; }
        public DateTimeOffset CheckedAtUtc { get; set; } = DateTimeOffset.MinValue;
        public string Summary { get; set; } = "";
    }

    public sealed class RemoteDriveFallbackAdapter
    {
        public const int DefaultStaleThresholdSeconds = 900;
        private const string InboxStateFileName = "inbox-state.json";
        private const string ManifestFileName = "manifest.json";
        private const string ResultFileName = "result.json";
        private const string ClaimSuffix = ".claim.json";

        private readonly string inboxRoot;
        private readonly Func<DateTimeOffset> clock;
        private readonly int staleThresholdSeconds;

        public RemoteDriveFallbackAdapter(
            string? inboxRoot = null,
            Func<DateTimeOffset>? clock = null,
            int staleThresholdSeconds = DefaultStaleThresholdSeconds)
        {
            this.inboxRoot = ResolveInboxRoot(inboxRoot);
            this.clock = clock ?? (() => DateTimeOffset.UtcNow);
            this.staleThresholdSeconds = Math.Max(1, staleThresholdSeconds);
        }

        public string InboxRoot { get { return inboxRoot; } }

        public static string ResolveInboxRoot(string? explicitRoot)
        {
            string? value = explicitRoot;
            if (string.IsNullOrWhiteSpace(value))
            {
                value = Environment.GetEnvironmentVariable("SZA_INBOX_ROOT");
            }
            if (string.IsNullOrWhiteSpace(value))
            {
                value = Path.Combine("C:\\", "GD", "SZA", "ticket-inbox");
            }
            return Path.GetFullPath(value!).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        }

        public DriveOfflineQueueStatus GetStatus()
        {
            DateTimeOffset now = clock();
            var status = new DriveOfflineQueueStatus
            {
                InboxRoot = inboxRoot,
                CheckedAtUtc = now,
                WatcherRunning = CheckWatcherMutexExists(inboxRoot),
            };

            if (!Directory.Exists(inboxRoot))
            {
                status.Available = false;
                status.Summary = "Offline Drive inbox not found";
                return status;
            }

            status.Available = true;
            long? oldestAge = null;
            string? oldestId = null;

            string newDir = Path.Combine(inboxRoot, "new");
            if (Directory.Exists(newDir))
            {
                foreach (string packetDir in SafeGetDirectories(newDir))
                {
                    status.NewCount++;
                    string packetId = Path.GetFileName(packetDir);
                    string manifestPath = Path.Combine(packetDir, ManifestFileName);
                    if (File.Exists(manifestPath)) status.NewReadyCount++;
                    else status.NewIncompleteCount++;

                    DateTimeOffset modified = GetDirectoryWriteTimeUtc(packetDir);
                    long age = ComputeAgeSeconds(now, modified);
                    if (age >= staleThresholdSeconds) status.StaleCount++;
                    if (!oldestAge.HasValue || age > oldestAge.Value)
                    {
                        oldestAge = age;
                        oldestId = packetId;
                    }
                }
            }

            string processingDir = Path.Combine(inboxRoot, "processing");
            if (Directory.Exists(processingDir))
            {
                foreach (string packetDir in SafeGetDirectories(processingDir))
                {
                    status.ProcessingCount++;
                    string packetId = Path.GetFileName(packetDir);
                    string claimPath = Path.Combine(processingDir, packetId + ClaimSuffix);
                    DateTimeOffset heartbeat = TryReadTimestampField(claimPath, "updatedAt")
                        ?? TryReadTimestampField(claimPath, "startedAt")
                        ?? GetDirectoryWriteTimeUtc(packetDir);
                    long age = ComputeAgeSeconds(now, heartbeat);
                    if (age >= staleThresholdSeconds) status.StaleCount++;
                    if (!oldestAge.HasValue || age > oldestAge.Value)
                    {
                        oldestAge = age;
                        oldestId = packetId;
                    }
                }
            }

            string doneDir = Path.Combine(inboxRoot, "done");
            Dictionary<string, HashSet<string>> decidedByPacket = ReadDrainState(
                Path.Combine(inboxRoot, InboxStateFileName),
                out DateTimeOffset? lastDrainUpdatedUtc);
            status.LastDrainUpdatedUtc = lastDrainUpdatedUtc;

            if (Directory.Exists(doneDir))
            {
                foreach (string packetDir in SafeGetDirectories(doneDir))
                {
                    status.DoneCount++;
                    string packetId = Path.GetFileName(packetDir);
                    string resultPath = Path.Combine(packetDir, ResultFileName);
                    if (!File.Exists(resultPath)) continue;

                    CountUndecidedTickets(resultPath, packetId, decidedByPacket, status, now, ref oldestAge, ref oldestId);
                }
            }

            string failedDir = Path.Combine(inboxRoot, "failed");
            if (Directory.Exists(failedDir))
            {
                status.FailedCount = SafeGetDirectories(failedDir).Length;
            }

            status.OldestPendingAgeSeconds = oldestAge;
            status.OldestPendingPacketId = oldestId;
            status.Summary = FormatSummary(status);
            return status;
        }

        private static bool CheckWatcherMutexExists(string root)
        {
            string upper = root.ToUpperInvariant();
            byte[] hash = SHA256.HashData(Encoding.UTF8.GetBytes(upper));
            string hex16 = Convert.ToHexString(hash).Substring(0, 16);
            string mutexName = "Global\\SZA-inbox-watcher-" + hex16;
            try
            {
                if (Mutex.TryOpenExisting(mutexName, out Mutex? existing))
                {
                    existing.Dispose();
                    return true;
                }
            }
            catch (UnauthorizedAccessException)
            {
                return true;
            }
            catch (IOException)
            {
                return false;
            }
            catch (WaitHandleCannotBeOpenedException)
            {
                return false;
            }
            catch (PlatformNotSupportedException)
            {
                return false;
            }
            return false;
        }

        private static string[] SafeGetDirectories(string path)
        {
            try
            {
                return PqFileEngineBridge.ListDirectories(path);
            }
            catch (IOException)
            {
                return Array.Empty<string>();
            }
            catch (UnauthorizedAccessException)
            {
                return Array.Empty<string>();
            }
        }

        private static DateTimeOffset GetDirectoryWriteTimeUtc(string path)
        {
            try
            {
                return new DateTimeOffset(Directory.GetLastWriteTimeUtc(path), TimeSpan.Zero);
            }
            catch (IOException)
            {
                return DateTimeOffset.UtcNow;
            }
            catch (UnauthorizedAccessException)
            {
                return DateTimeOffset.UtcNow;
            }
        }

        private static long ComputeAgeSeconds(DateTimeOffset now, DateTimeOffset timestampUtc)
        {
            double seconds = (now - timestampUtc).TotalSeconds;
            if (seconds < 0) return 0;
            return (long)Math.Floor(seconds);
        }

        private static DateTimeOffset? TryReadTimestampField(string jsonPath, string fieldName)
        {
            if (!File.Exists(jsonPath)) return null;
            try
            {
                string text = RemoteFileIo.ReadAllTextShared(jsonPath);
                using (JsonDocument doc = JsonDocument.Parse(text))
                {
                    if (doc.RootElement.ValueKind != JsonValueKind.Object) return null;
                    if (!doc.RootElement.TryGetProperty(fieldName, out JsonElement prop)) return null;
                    if (prop.ValueKind != JsonValueKind.String) return null;
                    return TryParseUtcTimestamp(prop.GetString());
                }
            }
            catch (IOException)
            {
                return null;
            }
            catch (UnauthorizedAccessException)
            {
                return null;
            }
            catch (JsonException)
            {
                return null;
            }
        }

        private static DateTimeOffset? TryParseUtcTimestamp(string? raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return null;
            if (DateTimeOffset.TryParse(
                raw,
                CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal,
                out DateTimeOffset parsed))
            {
                return parsed;
            }
            return null;
        }

        private static Dictionary<string, HashSet<string>> ReadDrainState(string statePath, out DateTimeOffset? lastUpdatedUtc)
        {
            lastUpdatedUtc = null;
            var decidedByPacket = new Dictionary<string, HashSet<string>>(StringComparer.Ordinal);
            if (!File.Exists(statePath)) return decidedByPacket;

            try
            {
                string text = RemoteFileIo.ReadAllTextShared(statePath);
                using (JsonDocument doc = JsonDocument.Parse(text))
                {
                    if (doc.RootElement.ValueKind != JsonValueKind.Object) return decidedByPacket;
                    if (doc.RootElement.TryGetProperty("updatedAt", out JsonElement updatedEl) && updatedEl.ValueKind == JsonValueKind.String)
                    {
                        lastUpdatedUtc = TryParseUtcTimestamp(updatedEl.GetString());
                    }

                    if (!doc.RootElement.TryGetProperty("packets", out JsonElement packetsEl) || packetsEl.ValueKind != JsonValueKind.Object)
                    {
                        return decidedByPacket;
                    }

                    foreach (JsonProperty packetProp in packetsEl.EnumerateObject())
                    {
                        if (packetProp.Value.ValueKind != JsonValueKind.Object) continue;
                        if (!packetProp.Value.TryGetProperty("executions", out JsonElement execEl) || execEl.ValueKind != JsonValueKind.Object)
                        {
                            continue;
                        }

                        var decidedSet = new HashSet<string>(StringComparer.Ordinal);
                        foreach (JsonProperty ticketProp in execEl.EnumerateObject())
                        {
                            if (ticketProp.Value.ValueKind != JsonValueKind.Object) continue;
                            if (!ticketProp.Value.TryGetProperty("execution", out JsonElement stateEl) || stateEl.ValueKind != JsonValueKind.String)
                            {
                                continue;
                            }
                            string execState = stateEl.GetString() ?? "";
                            if (!string.Equals(execState, "launching", StringComparison.Ordinal) && execState.Length > 0)
                            {
                                decidedSet.Add(ticketProp.Name);
                            }
                        }

                        if (decidedSet.Count > 0)
                        {
                            decidedByPacket[packetProp.Name] = decidedSet;
                        }
                    }
                }
            }
            catch (IOException)
            {
                return new Dictionary<string, HashSet<string>>(StringComparer.Ordinal);
            }
            catch (UnauthorizedAccessException)
            {
                return new Dictionary<string, HashSet<string>>(StringComparer.Ordinal);
            }
            catch (JsonException)
            {
                return new Dictionary<string, HashSet<string>>(StringComparer.Ordinal);
            }

            return decidedByPacket;
        }

        private static void CountUndecidedTickets(
            string resultPath,
            string packetId,
            Dictionary<string, HashSet<string>> decidedByPacket,
            DriveOfflineQueueStatus status,
            DateTimeOffset now,
            ref long? oldestAge,
            ref string? oldestId)
        {
            try
            {
                string text = RemoteFileIo.ReadAllTextShared(resultPath);
                using (JsonDocument doc = JsonDocument.Parse(text))
                {
                    if (doc.RootElement.ValueKind != JsonValueKind.Object) return;
                    if (!doc.RootElement.TryGetProperty("tickets", out JsonElement ticketsEl) || ticketsEl.ValueKind != JsonValueKind.Array)
                    {
                        return;
                    }

                    decidedByPacket.TryGetValue(packetId, out HashSet<string>? decidedSet);
                    int waitingInPacket = 0;
                    foreach (JsonElement item in ticketsEl.EnumerateArray())
                    {
                        if (item.ValueKind != JsonValueKind.String) continue;
                        string ticket = item.GetString() ?? "";
                        if (!IsTicketRef(ticket)) continue;
                        if (decidedSet != null && decidedSet.Contains(ticket)) continue;
                        waitingInPacket++;
                    }

                    if (waitingInPacket <= 0) return;
                    status.FiledWaitingDrainCount += waitingInPacket;

                    if (doc.RootElement.TryGetProperty("at", out JsonElement atEl) && atEl.ValueKind == JsonValueKind.String)
                    {
                        DateTimeOffset? at = TryParseUtcTimestamp(atEl.GetString());
                        if (at.HasValue)
                        {
                            long age = ComputeAgeSeconds(now, at.Value);
                            if (!oldestAge.HasValue || age > oldestAge.Value)
                            {
                                oldestAge = age;
                                oldestId = packetId;
                            }
                        }
                    }
                }
            }
            catch (IOException)
            {
            }
            catch (UnauthorizedAccessException)
            {
            }
            catch (JsonException)
            {
            }
        }

        private static bool IsTicketRef(string value)
        {
            int colon = value.IndexOf(':');
            if (colon <= 0 || colon >= value.Length - 1) return false;
            foreach (char c in value)
            {
                if (char.IsWhiteSpace(c)) return false;
            }
            return true;
        }

        private static string FormatSummary(DriveOfflineQueueStatus status)
        {
            string watcher = status.WatcherRunning ? "watcher active" : "watcher idle";
            return string.Format(
                CultureInfo.InvariantCulture,
                "Drive inbox: {0} new ({1} ready, {2} incomplete), {3} processing, {4} awaiting drain, {5} failed, {6} stale ({7})",
                status.NewCount,
                status.NewReadyCount,
                status.NewIncompleteCount,
                status.ProcessingCount,
                status.FiledWaitingDrainCount,
                status.FailedCount,
                status.StaleCount,
                watcher);
        }
    }
}
