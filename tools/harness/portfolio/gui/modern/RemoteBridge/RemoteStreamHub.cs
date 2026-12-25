#nullable enable
// CANONR-1020 (child 3/6 of CANONR-0943): bounded sequenced event ring buffer, topic subscriptions,
// delta replay with gap resync signaling, optional gzip/deflate compression, and instant device/all teardown.
// Pure .NET: no sockets, no listeners, no process starts, no WPF.
using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Channels;

namespace PQShell.Modern.RemoteBridge
{
    public enum RemoteStreamCompression
    {
        None = 0,
        Gzip = 1,
        Deflate = 2,
    }

    public static class RemoteStreamTopics
    {
        public const string Portfolio = "portfolio";
        public const string Queues = "queues";
        public const string Workers = "workers";
        public const string Terminal = "terminal";
        public const string Alerts = "alerts";
        /// <summary>CANONR-1073: build.* progress of a remote debug APK build (Android CANONR-1029 Remote Build & Deliver).</summary>
        public const string Builds = "builds";

        private static readonly string[] AllTopics = new string[]
        {
            Portfolio,
            Queues,
            Workers,
            Terminal,
            Alerts,
            Builds,
        };

        private static readonly HashSet<string> TopicSet = new HashSet<string>(AllTopics, StringComparer.Ordinal);

        public static IReadOnlyList<string> All { get { return AllTopics; } }

        public static string Normalize(string? topic)
        {
            return (topic ?? "").Trim().ToLowerInvariant();
        }

        public static bool IsValid(string? topic)
        {
            string normalized = Normalize(topic);
            return normalized.Length > 0 && TopicSet.Contains(normalized);
        }
    }

    public static class RemoteStreamCodec
    {
        private const int DecompressBufferBytes = 4096;

        public static bool TryParseCompression(string? value, out RemoteStreamCompression compression)
        {
            string norm = (value ?? "").Trim().ToLowerInvariant();
            if (norm.Length == 0 || string.Equals(norm, "none", StringComparison.Ordinal))
            {
                compression = RemoteStreamCompression.None;
                return true;
            }
            if (string.Equals(norm, "gzip", StringComparison.Ordinal))
            {
                compression = RemoteStreamCompression.Gzip;
                return true;
            }
            if (string.Equals(norm, "deflate", StringComparison.Ordinal))
            {
                compression = RemoteStreamCompression.Deflate;
                return true;
            }
            compression = RemoteStreamCompression.None;
            return false;
        }

        public static byte[] Compress(byte[] data, RemoteStreamCompression compression)
        {
            if (data == null) throw new ArgumentNullException(nameof(data));
            if (compression == RemoteStreamCompression.None) return data;

            using (var output = new MemoryStream())
            {
                if (compression == RemoteStreamCompression.Gzip)
                {
                    using (var gzip = new GZipStream(output, CompressionLevel.Fastest, true))
                    {
                        gzip.Write(data, 0, data.Length);
                    }
                }
                else if (compression == RemoteStreamCompression.Deflate)
                {
                    using (var deflate = new DeflateStream(output, CompressionLevel.Fastest, true))
                    {
                        deflate.Write(data, 0, data.Length);
                    }
                }
                else
                {
                    throw new ArgumentOutOfRangeException(nameof(compression), "Unsupported compression mode.");
                }
                return output.ToArray();
            }
        }

        public static byte[] Decompress(byte[] data, RemoteStreamCompression compression, int maxDecompressedBytes)
        {
            if (data == null) throw new ArgumentNullException(nameof(data));
            if (maxDecompressedBytes < 0) throw new ArgumentOutOfRangeException(nameof(maxDecompressedBytes));

            if (compression == RemoteStreamCompression.None)
            {
                if (data.Length > maxDecompressedBytes)
                {
                    throw new InvalidDataException("Frame payload exceeds maximum allowed size.");
                }
                return data;
            }

            using (var input = new MemoryStream(data, false))
            using (Stream decompressor = CreateDecompressor(input, compression))
            using (var output = new MemoryStream())
            {
                byte[] buffer = new byte[DecompressBufferBytes];
                long total = 0;
                while (true)
                {
                    int read = decompressor.Read(buffer, 0, buffer.Length);
                    if (read <= 0) break;
                    total += read;
                    if (total > maxDecompressedBytes)
                    {
                        throw new InvalidDataException("Decompressed frame exceeds maximum allowed size.");
                    }
                    output.Write(buffer, 0, read);
                }
                return output.ToArray();
            }
        }

        private static Stream CreateDecompressor(Stream input, RemoteStreamCompression compression)
        {
            if (compression == RemoteStreamCompression.Gzip)
            {
                return new GZipStream(input, CompressionMode.Decompress, true);
            }
            if (compression == RemoteStreamCompression.Deflate)
            {
                return new DeflateStream(input, CompressionMode.Decompress, true);
            }
            throw new InvalidDataException("Unsupported compression mode.");
        }
    }

    public sealed class RemoteStreamEvent
    {
        public long Seq { get; set; }
        public string Topic { get; set; } = "";
        public string EventType { get; set; } = "";
        public DateTimeOffset TimestampUtc { get; set; } = DateTimeOffset.MinValue;
        public string? ProjectKey { get; set; }
        public string? EntityId { get; set; }
        public string DataJson { get; set; } = "{}";
    }

    public sealed class RemoteStreamFrame
    {
        public string Type { get; set; } = "";
        public long? Seq { get; set; }
        public long? OldestAvailableSeq { get; set; }
        public long? LatestSeq { get; set; }
        public string? Reason { get; set; }
        public RemoteStreamEvent? Event { get; set; }
        public DateTimeOffset TimestampUtc { get; set; } = DateTimeOffset.MinValue;
    }

    public sealed class RemoteStreamSubscription : IDisposable
    {
        private readonly Channel<RemoteStreamFrame> channel;
        private readonly HashSet<string> topicSet;
        private readonly CancellationTokenSource cts = new CancellationTokenSource();
        private readonly Action? onForceDisconnect;
        private int closed;
        private int callbackInvoked;
        private int disposed;
        private string disconnectReason = "";

        internal RemoteStreamSubscription(
            string subscriptionId,
            string deviceId,
            HashSet<string> topicSet,
            RemoteStreamCompression compression,
            int channelCapacity,
            Action? onForceDisconnect)
        {
            SubscriptionId = subscriptionId;
            DeviceId = deviceId;
            this.topicSet = topicSet;
            Topics = new List<string>(topicSet).AsReadOnly();
            Compression = compression;
            this.onForceDisconnect = onForceDisconnect;
            channel = Channel.CreateBounded<RemoteStreamFrame>(new BoundedChannelOptions(channelCapacity)
            {
                SingleReader = true,
                SingleWriter = false,
                FullMode = BoundedChannelFullMode.Wait,
            });
        }

        public string SubscriptionId { get; }
        public string DeviceId { get; }
        public IReadOnlyCollection<string> Topics { get; }
        public RemoteStreamCompression Compression { get; }
        public ChannelReader<RemoteStreamFrame> Reader { get { return channel.Reader; } }
        public bool IsClosed { get { return Volatile.Read(ref closed) != 0; } }
        public string DisconnectReason { get { return Volatile.Read(ref disconnectReason); } }
        public CancellationToken CancellationToken { get { return cts.Token; } }

        internal bool MatchesTopic(string topic)
        {
            return topicSet.Contains(topic);
        }

        internal bool TryEnqueue(RemoteStreamFrame frame)
        {
            if (IsClosed) return false;
            return channel.Writer.TryWrite(frame);
        }

        internal void ForceClose(string reason)
        {
            if (Interlocked.Exchange(ref closed, 1) == 0)
            {
                Volatile.Write(ref disconnectReason, reason ?? "");
                var finalFrame = new RemoteStreamFrame
                {
                    Type = "disconnected",
                    Reason = reason ?? "",
                    TimestampUtc = DateTimeOffset.UtcNow,
                };
                if (!channel.Writer.TryWrite(finalFrame))
                {
                    if (channel.Reader.TryRead(out RemoteStreamFrame? _))
                    {
                        channel.Writer.TryWrite(finalFrame);
                    }
                }
                channel.Writer.TryComplete();
                try
                {
                    cts.Cancel();
                }
                catch (ObjectDisposedException)
                {
                }
            }

            if (Interlocked.Exchange(ref callbackInvoked, 1) == 0)
            {
                onForceDisconnect?.Invoke();
            }
        }

        public void Dispose()
        {
            ForceClose("disposed");
            if (Interlocked.Exchange(ref disposed, 1) == 0)
            {
                cts.Dispose();
            }
        }
    }

    public sealed class RemoteStreamHub
    {
        public const int DefaultRingCapacity = 1024;
        public const int SubscriptionChannelCapacity = 256;

        private readonly object gate = new object();
        private readonly RemoteStreamEvent[] ring;
        private readonly int ringCapacity;
        private readonly Func<DateTimeOffset> clock;
        private readonly Dictionary<string, RemoteStreamSubscription> subscriptions =
            new Dictionary<string, RemoteStreamSubscription>(StringComparer.Ordinal);
        private int writePos;
        private int count;
        private long currentSeq;

        public RemoteStreamHub(int ringCapacity = DefaultRingCapacity, Func<DateTimeOffset>? clock = null)
        {
            this.ringCapacity = Math.Max(1, ringCapacity);
            ring = new RemoteStreamEvent[this.ringCapacity];
            this.clock = clock ?? (() => DateTimeOffset.UtcNow);
        }

        public int RingCapacity { get { return ringCapacity; } }

        public long CurrentSeq
        {
            get { lock (gate) { return currentSeq; } }
        }

        public long OldestSeq
        {
            get { lock (gate) { return count == 0 ? 0 : currentSeq - count + 1; } }
        }

        public int BufferedCount
        {
            get { lock (gate) { return count; } }
        }

        public int ActiveSubscriberCount
        {
            get { lock (gate) { return subscriptions.Count; } }
        }

        public int GetDeviceSubscriberCount(string deviceId)
        {
            if (string.IsNullOrEmpty(deviceId)) return 0;
            lock (gate)
            {
                int total = 0;
                foreach (RemoteStreamSubscription sub in subscriptions.Values)
                {
                    if (string.Equals(sub.DeviceId, deviceId, StringComparison.Ordinal)) total++;
                }
                return total;
            }
        }

        public RemoteStreamEvent Publish(
            string topic,
            string eventType,
            string dataJson,
            string? projectKey = null,
            string? entityId = null)
        {
            string normalizedTopic = RemoteStreamTopics.Normalize(topic);
            if (!RemoteStreamTopics.IsValid(normalizedTopic))
            {
                throw new ArgumentException("Unknown stream topic: " + topic, nameof(topic));
            }

            DateTimeOffset now = clock();
            string safeEventType = RemoteRedactor.RedactText(eventType);
            string? safeProject = string.IsNullOrEmpty(projectKey) ? null : RemoteRedactor.RedactText(projectKey);
            string? safeEntity = string.IsNullOrEmpty(entityId) ? null : RemoteRedactor.RedactText(entityId);
            string safeDataJson = RedactPayloadJson(dataJson);

            var closedSubs = new List<RemoteStreamSubscription>();
            RemoteStreamEvent ev;

            lock (gate)
            {
                currentSeq++;
                ev = new RemoteStreamEvent
                {
                    Seq = currentSeq,
                    Topic = normalizedTopic,
                    EventType = safeEventType,
                    TimestampUtc = now,
                    ProjectKey = safeProject,
                    EntityId = safeEntity,
                    DataJson = safeDataJson,
                };

                ring[writePos] = ev;
                writePos = (writePos + 1) % ringCapacity;
                if (count < ringCapacity) count++;

                var frame = new RemoteStreamFrame
                {
                    Type = "event",
                    Seq = ev.Seq,
                    Event = ev,
                    TimestampUtc = now,
                };

                long oldest = currentSeq - count + 1;
                foreach (RemoteStreamSubscription sub in subscriptions.Values)
                {
                    if (sub.IsClosed)
                    {
                        closedSubs.Add(sub);
                        continue;
                    }
                    if (!sub.MatchesTopic(normalizedTopic)) continue;
                    if (!sub.TryEnqueue(frame))
                    {
                        // Channel full: signal resync on the next read slot or drop the slow consumer cleanly.
                        var resync = new RemoteStreamFrame
                        {
                            Type = "resync.required",
                            OldestAvailableSeq = oldest,
                            LatestSeq = currentSeq,
                            Reason = "slow-consumer",
                            TimestampUtc = now,
                        };
                        if (sub.Reader.TryRead(out RemoteStreamFrame? _))
                        {
                            sub.TryEnqueue(resync);
                        }
                    }
                }

                foreach (RemoteStreamSubscription dead in closedSubs)
                {
                    subscriptions.Remove(dead.SubscriptionId);
                }
            }

            return ev;
        }

        public RemoteStreamSubscription Subscribe(
            string deviceId,
            IEnumerable<string>? topics,
            long? sinceSeq = null,
            RemoteStreamCompression compression = RemoteStreamCompression.None,
            Action? onForceDisconnect = null)
        {
            if (string.IsNullOrWhiteSpace(deviceId))
            {
                throw new ArgumentException("deviceId is required", nameof(deviceId));
            }

            HashSet<string> topicSet = BuildTopicSet(topics);
            string subId = Guid.NewGuid().ToString("N");
            var subscription = new RemoteStreamSubscription(
                subId,
                deviceId.Trim(),
                topicSet,
                compression,
                SubscriptionChannelCapacity,
                onForceDisconnect);

            DateTimeOffset now = clock();
            lock (gate)
            {
                long oldest = count == 0 ? 0 : currentSeq - count + 1;
                long? oldestNullable = count > 0 ? oldest : (long?)null;

                subscription.TryEnqueue(new RemoteStreamFrame
                {
                    Type = "subscribed",
                    Seq = currentSeq,
                    OldestAvailableSeq = oldestNullable,
                    LatestSeq = currentSeq,
                    TimestampUtc = now,
                });

                if (sinceSeq.HasValue)
                {
                    long reqSeq = sinceSeq.Value;
                    if (reqSeq < 0)
                    {
                        subscription.TryEnqueue(new RemoteStreamFrame
                        {
                            Type = "resync.required",
                            OldestAvailableSeq = oldestNullable,
                            LatestSeq = currentSeq,
                            Reason = "invalid-since-seq",
                            TimestampUtc = now,
                        });
                    }
                    else if (reqSeq > currentSeq)
                    {
                        subscription.TryEnqueue(new RemoteStreamFrame
                        {
                            Type = "resync.required",
                            OldestAvailableSeq = oldestNullable,
                            LatestSeq = currentSeq,
                            Reason = "client-ahead",
                            TimestampUtc = now,
                        });
                    }
                    else if (reqSeq < currentSeq)
                    {
                        if (count == 0 || reqSeq < oldest - 1)
                        {
                            subscription.TryEnqueue(new RemoteStreamFrame
                            {
                                Type = "resync.required",
                                OldestAvailableSeq = oldestNullable,
                                LatestSeq = currentSeq,
                                Reason = "sequence-gap",
                                TimestampUtc = now,
                            });
                        }
                        else
                        {
                            int start = (writePos - count + ringCapacity) % ringCapacity;
                            int matchingCount = 0;
                            for (int i = 0; i < count; i++)
                            {
                                RemoteStreamEvent candidate = ring[(start + i) % ringCapacity];
                                if (candidate.Seq > reqSeq && subscription.MatchesTopic(candidate.Topic))
                                {
                                    matchingCount++;
                                }
                            }

                            if (matchingCount > SubscriptionChannelCapacity - 2)
                            {
                                subscription.TryEnqueue(new RemoteStreamFrame
                                {
                                    Type = "resync.required",
                                    OldestAvailableSeq = oldestNullable,
                                    LatestSeq = currentSeq,
                                    Reason = "replay-too-large",
                                    TimestampUtc = now,
                                });
                            }
                            else
                            {
                                for (int i = 0; i < count; i++)
                                {
                                    RemoteStreamEvent candidate = ring[(start + i) % ringCapacity];
                                    if (candidate.Seq > reqSeq && subscription.MatchesTopic(candidate.Topic))
                                    {
                                        subscription.TryEnqueue(new RemoteStreamFrame
                                        {
                                            Type = "event",
                                            Seq = candidate.Seq,
                                            Event = candidate,
                                            TimestampUtc = candidate.TimestampUtc,
                                        });
                                    }
                                }
                            }
                        }
                    }
                }

                subscriptions[subId] = subscription;
            }

            return subscription;
        }

        public bool Unsubscribe(string subscriptionId)
        {
            if (string.IsNullOrEmpty(subscriptionId)) return false;
            lock (gate)
            {
                return subscriptions.Remove(subscriptionId);
            }
        }

        public int DisconnectDevice(string deviceId, string reason = "device-revoked")
        {
            if (string.IsNullOrEmpty(deviceId)) return 0;
            List<RemoteStreamSubscription> targets;
            lock (gate)
            {
                targets = new List<RemoteStreamSubscription>();
                foreach (RemoteStreamSubscription sub in subscriptions.Values)
                {
                    if (string.Equals(sub.DeviceId, deviceId, StringComparison.Ordinal))
                    {
                        targets.Add(sub);
                    }
                }
                foreach (RemoteStreamSubscription sub in targets)
                {
                    subscriptions.Remove(sub.SubscriptionId);
                }
            }

            // Close outside lock so force-disconnect callbacks never deadlock against hub locks.
            foreach (RemoteStreamSubscription sub in targets)
            {
                sub.ForceClose(reason);
            }
            return targets.Count;
        }

        public int DisconnectAll(string reason = "bridge-stopped")
        {
            List<RemoteStreamSubscription> targets;
            lock (gate)
            {
                targets = new List<RemoteStreamSubscription>(subscriptions.Values);
                subscriptions.Clear();
            }

            foreach (RemoteStreamSubscription sub in targets)
            {
                sub.ForceClose(reason);
            }
            return targets.Count;
        }

        private static HashSet<string> BuildTopicSet(IEnumerable<string>? topics)
        {
            var result = new HashSet<string>(StringComparer.Ordinal);
            if (topics == null)
            {
                foreach (string topic in RemoteStreamTopics.All) result.Add(topic);
                return result;
            }

            bool sawAny = false;
            foreach (string raw in topics)
            {
                if (raw == null) continue;
                string trimmed = raw.Trim();
                if (trimmed.Length == 0) continue;
                sawAny = true;
                string norm = RemoteStreamTopics.Normalize(trimmed);
                if (RemoteStreamTopics.IsValid(norm))
                {
                    result.Add(norm);
                }
            }

            if (!sawAny)
            {
                foreach (string topic in RemoteStreamTopics.All) result.Add(topic);
                return result;
            }
            if (result.Count == 0)
            {
                throw new ArgumentException("At least one valid stream topic is required.", nameof(topics));
            }
            return result;
        }

        internal static string RedactPayloadJson(string? rawJson)
        {
            if (string.IsNullOrWhiteSpace(rawJson)) return "{}";
            string text = rawJson!;
            try
            {
                using (JsonDocument doc = JsonDocument.Parse(text))
                using (var ms = new MemoryStream())
                {
                    using (var writer = new Utf8JsonWriter(ms))
                    {
                        WriteRedactedElement(writer, doc.RootElement);
                    }
                    return Encoding.UTF8.GetString(ms.ToArray());
                }
            }
            catch (JsonException)
            {
                return RemoteRedactor.RedactText(text);
            }
        }

        private static void WriteRedactedElement(Utf8JsonWriter writer, JsonElement element)
        {
            switch (element.ValueKind)
            {
                case JsonValueKind.Object:
                    writer.WriteStartObject();
                    foreach (JsonProperty prop in element.EnumerateObject())
                    {
                        writer.WritePropertyName(prop.Name);
                        if (RemoteRedactor.IsSecretName(prop.Name))
                        {
                            writer.WriteStringValue(RemoteRedactor.Mask);
                        }
                        else
                        {
                            WriteRedactedElement(writer, prop.Value);
                        }
                    }
                    writer.WriteEndObject();
                    break;
                case JsonValueKind.Array:
                    writer.WriteStartArray();
                    foreach (JsonElement item in element.EnumerateArray())
                    {
                        WriteRedactedElement(writer, item);
                    }
                    writer.WriteEndArray();
                    break;
                case JsonValueKind.String:
                    writer.WriteStringValue(RemoteRedactor.RedactText(element.GetString()));
                    break;
                default:
                    element.WriteTo(writer);
                    break;
            }
        }
    }
}
