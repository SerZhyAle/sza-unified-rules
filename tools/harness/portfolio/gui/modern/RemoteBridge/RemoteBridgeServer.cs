#nullable enable
// CANONR-1020 (child 3/6 of CANONR-0943): opt-in TLS 1.2/1.3 direct listening port for PQShell remote control.
// Strict invariant 11 lifecycle: zero sockets opened on construction or while Enabled == false; binds only on
// explicit StartAsync() when Enabled is true; StopAsync() immediately closes the listener and drops all clients.
// Never serves plaintext HTTP or unencrypted TCP; authenticates every endpoint except single-use token /v1/pair.
using System;
using System.Buffers.Binary;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.RemoteBridge
{
    public static class RemoteBridgeEndpoints
    {
        public const string Pair = "/v1/pair";
        public const string Command = "/v1/command";
        public const string Stream = "/v1/stream";
        public const string Health = "/v1/health";
    }

    public static class RemoteWireFraming
    {
        public const byte ProtocolVersion = 1;
        public const int HeaderBytes = 6;
        public const int MaxCommandPayloadBytes = 65536;
        public const int MaxWireFrameBytes = 131072;
        public const int MaxDecompressedFrameBytes = 262144;
        private const byte CompressionMask = 0x03;

        public static async Task WriteFrameAsync(
            Stream stream,
            byte[] utf8Json,
            RemoteStreamCompression compression,
            CancellationToken ct)
        {
            if (stream == null) throw new ArgumentNullException(nameof(stream));
            if (utf8Json == null) throw new ArgumentNullException(nameof(utf8Json));

            byte[] body = RemoteStreamCodec.Compress(utf8Json, compression);
            if (body.Length > MaxWireFrameBytes)
            {
                throw new InvalidDataException("Encoded frame exceeds maximum wire size.");
            }

            byte[] header = new byte[HeaderBytes];
            header[0] = ProtocolVersion;
            header[1] = (byte)(((int)compression) & CompressionMask);
            BinaryPrimitives.WriteUInt32BigEndian(header.AsSpan(2, 4), (uint)body.Length);

            await stream.WriteAsync(header, 0, HeaderBytes, ct).ConfigureAwait(false);
            if (body.Length > 0)
            {
                await stream.WriteAsync(body, 0, body.Length, ct).ConfigureAwait(false);
            }
            await stream.FlushAsync(ct).ConfigureAwait(false);
        }

        public static Task WriteJsonAsync<T>(
            Stream stream,
            T payload,
            RemoteStreamCompression compression,
            CancellationToken ct)
        {
            byte[] json = JsonSerializer.SerializeToUtf8Bytes(payload, RemoteJson.Options);
            return WriteFrameAsync(stream, json, compression, ct);
        }

        public static async Task<(byte[] Payload, RemoteStreamCompression Compression)?> ReadFrameAsync(
            Stream stream,
            int maxWireBytes,
            int maxDecompressedBytes,
            CancellationToken ct)
        {
            if (stream == null) throw new ArgumentNullException(nameof(stream));

            byte[] header = new byte[HeaderBytes];
            int firstRead = await stream.ReadAsync(header, 0, HeaderBytes, ct).ConfigureAwait(false);
            if (firstRead == 0) return null;

            int totalHeader = firstRead;
            while (totalHeader < HeaderBytes)
            {
                int n = await stream.ReadAsync(header, totalHeader, HeaderBytes - totalHeader, ct).ConfigureAwait(false);
                if (n == 0) throw new InvalidDataException("Truncated frame header.");
                totalHeader += n;
            }

            if (header[0] != ProtocolVersion)
            {
                throw new InvalidDataException("Unsupported frame protocol version.");
            }

            byte rawFlags = header[1];
            if ((rawFlags & ~CompressionMask) != 0)
            {
                throw new InvalidDataException("Unknown frame header flags.");
            }

            int compressionValue = rawFlags & CompressionMask;
            if (compressionValue > (int)RemoteStreamCompression.Deflate)
            {
                throw new InvalidDataException("Unsupported frame compression flag.");
            }
            var compression = (RemoteStreamCompression)compressionValue;

            uint length = BinaryPrimitives.ReadUInt32BigEndian(header.AsSpan(2, 4));
            if (length > (uint)maxWireBytes)
            {
                throw new InvalidDataException("Frame payload exceeds maximum wire size.");
            }

            byte[] body = new byte[length];
            int readTotal = 0;
            while (readTotal < body.Length)
            {
                int n = await stream.ReadAsync(body, readTotal, body.Length - readTotal, ct).ConfigureAwait(false);
                if (n == 0) throw new InvalidDataException("Truncated frame payload.");
                readTotal += n;
            }

            byte[] payload = RemoteStreamCodec.Decompress(body, compression, maxDecompressedBytes);
            return (payload, compression);
        }
    }

    public sealed class RemoteStreamSubscribeRequest
    {
        public RemoteSignedRequest Auth { get; set; } = new RemoteSignedRequest();
        public List<string> Topics { get; set; } = new List<string>();
        public long? SinceSeq { get; set; }
        public string Compression { get; set; } = "none";
    }

    public sealed class RemoteWireRequest
    {
        public int V { get; set; } = 1;
        public string Endpoint { get; set; } = "";
        public RemotePairingEnrollmentRequest? Pair { get; set; }
        public RemoteSignedRequest? Command { get; set; }
        public RemoteStreamSubscribeRequest? Stream { get; set; }
        public RemoteSignedRequest? Auth { get; set; }
    }

    public sealed class RemoteHealthStatus
    {
        public bool Listening { get; set; }
        public int BoundPort { get; set; }
        public string CertSha256Fingerprint { get; set; } = "";
        public string SpkiSha256Fingerprint { get; set; } = "";
        public int ActiveConnections { get; set; }
        public int ActiveStreams { get; set; }
        public DateTimeOffset ServerTimeUtc { get; set; } = DateTimeOffset.MinValue;
        public DriveOfflineQueueStatus? DriveOfflineQueueStatus { get; set; }
    }

    public sealed class RemoteWireResponse
    {
        public int V { get; set; } = 1;
        public string Endpoint { get; set; } = "";
        public bool Ok { get; set; }
        public RemoteOutcome Outcome { get; set; } = RemoteOutcome.Refused;
        public int ExitCode { get; set; } = 1;
        public string Reason { get; set; } = "";
        public RemotePairingResult? PairResult { get; set; }
        public RemoteCommandResult? CommandResult { get; set; }
        public RemoteHealthStatus? Health { get; set; }
    }

    public sealed class RemoteBridgeStartResult
    {
        public bool Started { get; set; }
        public string Reason { get; set; } = "";
        public int BoundPort { get; set; }
        public string BindAddress { get; set; } = "";
        public string CertSha256Fingerprint { get; set; } = "";
        public string SpkiSha256Fingerprint { get; set; } = "";
    }

    public sealed class RemoteBridgeServerOptions
    {
        public int MaxConnectionsPerDevice { get; set; } = 4;
        public int MaxTotalConnections { get; set; } = 32;
        public TimeSpan HandshakeTimeout { get; set; } = TimeSpan.FromSeconds(5);
        public TimeSpan RequestReadTimeout { get; set; } = TimeSpan.FromSeconds(15);
        public TimeSpan HeartbeatInterval { get; set; } = TimeSpan.FromSeconds(15);
        public TimeSpan ReplayPruneInterval { get; set; } = TimeSpan.FromMinutes(5);
        /// <summary>How often a live stream is judged again against the stored mode and grants.</summary>
        public TimeSpan StreamAccessCheckInterval { get; set; } = TimeSpan.FromSeconds(1);
        public bool AllowEphemeralPortForTesting { get; set; }
        public int? OverrideBindPort { get; set; }
    }

    public sealed class RemoteBridgeServer : IDisposable
    {
        private sealed class ActiveConnection : IDisposable
        {
            private readonly TcpClient tcpClient;
            private readonly CancellationTokenSource cts;
            private readonly SemaphoreSlim writeGate = new SemaphoreSlim(1, 1);
            private SslStream? sslStream;
            private int aborted;
            private string deviceId = "";

            public ActiveConnection(string id, TcpClient tcpClient, CancellationToken serverToken)
            {
                Id = id;
                this.tcpClient = tcpClient;
                cts = CancellationTokenSource.CreateLinkedTokenSource(serverToken);
            }

            public string Id { get; }
            public CancellationToken Token { get { return cts.Token; } }
            public string DeviceId { get { return Volatile.Read(ref deviceId); } }
            public bool IsStream { get; set; }
            public bool CountedForDevice { get; set; }

            public void SetDeviceId(string id)
            {
                Volatile.Write(ref deviceId, id ?? "");
            }

            public SslStream? SslStream { get { return Volatile.Read(ref sslStream); } }

            public void AttachSslStream(SslStream stream)
            {
                Volatile.Write(ref sslStream, stream);
            }

            public async Task WriteJsonSafeAsync<T>(T payload, RemoteStreamCompression compression, CancellationToken ct)
            {
                SslStream? stream = sslStream;
                if (stream == null) throw new ObjectDisposedException(nameof(SslStream));
                await writeGate.WaitAsync(ct).ConfigureAwait(false);
                try
                {
                    await RemoteWireFraming.WriteJsonAsync(stream, payload, compression, ct).ConfigureAwait(false);
                }
                finally
                {
                    writeGate.Release();
                }
            }

            public void ForceAbort()
            {
                if (Interlocked.Exchange(ref aborted, 1) != 0) return;
                try { cts.Cancel(); } catch (ObjectDisposedException) { }
                try { sslStream?.Dispose(); } catch (IOException) { } catch (ObjectDisposedException) { }
                try { tcpClient.Close(); } catch (IOException) { } catch (ObjectDisposedException) { }
                try { tcpClient.Dispose(); } catch (IOException) { } catch (ObjectDisposedException) { }
            }

            public void Dispose()
            {
                ForceAbort();
                writeGate.Dispose();
                cts.Dispose();
            }
        }

        private readonly object lifecycleGate = new object();
        private readonly object deviceCountGate = new object();
        private readonly RemoteBridgeConfigStore configStore;
        private readonly RemoteTlsCertificateManager certManager;
        private readonly RemotePairingService pairingService;
        private readonly RemoteStreamHub streamHub;
        private readonly RemoteAuditLogStore auditLog;
        private readonly RemoteReplayRingStore? replayRing;
        private readonly Func<RemoteCommandEnvelope, EnrolledDeviceRecord, CancellationToken, Task<RemoteCommandResult>>? commandHandler;
        private readonly RemoteDriveFallbackAdapter? driveFallback;
        private readonly RemoteBridgeServerOptions options;
        private readonly Func<DateTimeOffset> clock;
        private readonly ConcurrentDictionary<string, ActiveConnection> connections =
            new ConcurrentDictionary<string, ActiveConnection>(StringComparer.Ordinal);
        private readonly Dictionary<string, int> deviceConnectionCounts =
            new Dictionary<string, int>(StringComparer.Ordinal);

        private TcpListener? listener;
        private RemoteTlsCertificateInfo? activeCert;
        private CancellationTokenSource? serverCts;
        private Task? acceptLoopTask;
        private Task? pruneLoopTask;
        private int isListening;
        private int boundPort;
        private IPEndPoint? boundEndPoint;
        private int activeStreams;
        private int disposed;

        public RemoteBridgeServer(
            RemoteBridgeConfigStore configStore,
            RemoteTlsCertificateManager certManager,
            RemotePairingService pairingService,
            RemoteStreamHub streamHub,
            RemoteAuditLogStore auditLog,
            RemoteReplayRingStore? replayRing = null,
            Func<RemoteCommandEnvelope, EnrolledDeviceRecord, CancellationToken, Task<RemoteCommandResult>>? commandHandler = null,
            RemoteDriveFallbackAdapter? driveFallback = null,
            RemoteBridgeServerOptions? options = null,
            Func<DateTimeOffset>? clock = null)
        {
            this.configStore = configStore ?? throw new ArgumentNullException(nameof(configStore));
            this.certManager = certManager ?? throw new ArgumentNullException(nameof(certManager));
            this.pairingService = pairingService ?? throw new ArgumentNullException(nameof(pairingService));
            this.streamHub = streamHub ?? throw new ArgumentNullException(nameof(streamHub));
            this.auditLog = auditLog ?? throw new ArgumentNullException(nameof(auditLog));
            this.replayRing = replayRing;
            this.commandHandler = commandHandler;
            this.driveFallback = driveFallback;
            this.options = options ?? new RemoteBridgeServerOptions();
            this.clock = clock ?? (() => DateTimeOffset.UtcNow);

            // Invariant 11: constructor opens zero sockets and starts zero listeners.
            this.pairingService.DeviceRevoked += OnDeviceRevoked;
        }

        public bool IsListening { get { return Volatile.Read(ref isListening) != 0; } }
        public int BoundPort { get { return Volatile.Read(ref boundPort); } }
        public IPEndPoint? BoundEndPoint { get { return Volatile.Read(ref boundEndPoint); } }
        public int ActiveConnectionCount { get { return connections.Count; } }
        public int ActiveStreamCount { get { return Volatile.Read(ref activeStreams); } }
        public string CertSha256Fingerprint
        {
            get
            {
                lock (lifecycleGate) { return activeCert != null ? activeCert.CertSha256Fingerprint : ""; }
            }
        }
        public string SpkiSha256Fingerprint
        {
            get
            {
                lock (lifecycleGate) { return activeCert != null ? activeCert.SpkiSha256Fingerprint : ""; }
            }
        }

        public Task<RemoteBridgeStartResult> StartAsync(CancellationToken ct = default)
        {
            ct.ThrowIfCancellationRequested();
            if (Volatile.Read(ref disposed) != 0)
            {
                return Task.FromResult(new RemoteBridgeStartResult { Started = false, Reason = "server-disposed" });
            }

            lock (lifecycleGate)
            {
                if (Volatile.Read(ref isListening) != 0 && activeCert != null && boundEndPoint != null)
                {
                    return Task.FromResult(new RemoteBridgeStartResult
                    {
                        Started = true,
                        Reason = "already-listening",
                        BoundPort = boundPort,
                        BindAddress = boundEndPoint.Address.ToString(),
                        CertSha256Fingerprint = activeCert.CertSha256Fingerprint,
                        SpkiSha256Fingerprint = activeCert.SpkiSha256Fingerprint,
                    });
                }

                RemoteBridgeConfig config = configStore.Load().Config;
                // Strict invariant 11 gate: never open a socket while Enabled is false.
                if (!config.Enabled)
                {
                    return Task.FromResult(new RemoteBridgeStartResult
                    {
                        Started = false,
                        Reason = "listening-is-off",
                    });
                }

                IPAddress bindIp;
                int bindPort;
                if (options.AllowEphemeralPortForTesting && options.OverrideBindPort.HasValue && options.OverrideBindPort.Value == 0)
                {
                    bindIp = IPAddress.Loopback;
                    bindPort = 0;
                }
                else
                {
                    if (!RemoteBridgeConfig.IsValidPort(config.ListenPort))
                    {
                        return Task.FromResult(new RemoteBridgeStartResult
                        {
                            Started = false,
                            Reason = "port-not-set",
                        });
                    }
                    bindPort = config.ListenPort;
                    if (!IPAddress.TryParse(config.BindAddress, out IPAddress? parsedIp))
                    {
                        bindIp = IPAddress.Loopback;
                    }
                    else
                    {
                        bindIp = parsedIp;
                    }
                }

                RemoteTlsCertificateInfo certInfo = certManager.EnsureCertificate(config);
                TcpListener tcp = new TcpListener(bindIp, bindPort);
                try
                {
                    tcp.Start();
                }
                catch
                {
                    certInfo.Dispose();
                    throw;
                }

                var localEp = (IPEndPoint)tcp.LocalEndpoint;
                activeCert = certInfo;
                listener = tcp;
                serverCts = new CancellationTokenSource();
                Volatile.Write(ref boundEndPoint, localEp);
                Volatile.Write(ref boundPort, localEp.Port);
                Volatile.Write(ref isListening, 1);

                CancellationToken token = serverCts.Token;
                acceptLoopTask = Task.Run(() => AcceptLoopAsync(tcp, certInfo.Certificate, token));
                if (replayRing != null && options.ReplayPruneInterval > TimeSpan.Zero)
                {
                    pruneLoopTask = Task.Run(() => PruneLoopAsync(token));
                }

                return Task.FromResult(new RemoteBridgeStartResult
                {
                    Started = true,
                    Reason = "listening",
                    BoundPort = localEp.Port,
                    BindAddress = localEp.Address.ToString(),
                    CertSha256Fingerprint = certInfo.CertSha256Fingerprint,
                    SpkiSha256Fingerprint = certInfo.SpkiSha256Fingerprint,
                });
            }
        }

        public async Task StopAsync()
        {
            TcpListener? oldListener;
            RemoteTlsCertificateInfo? oldCert;
            CancellationTokenSource? oldCts;
            Task? oldAccept;
            Task? oldPrune;

            lock (lifecycleGate)
            {
                Volatile.Write(ref isListening, 0);
                Volatile.Write(ref boundPort, 0);
                Volatile.Write(ref boundEndPoint, null);

                oldListener = listener;
                listener = null;
                oldCert = activeCert;
                activeCert = null;
                oldCts = serverCts;
                serverCts = null;
                oldAccept = acceptLoopTask;
                acceptLoopTask = null;
                oldPrune = pruneLoopTask;
                pruneLoopTask = null;
            }

            try { oldCts?.Cancel(); } catch (ObjectDisposedException) { }
            try { oldListener?.Stop(); } catch (SocketException) { } catch (ObjectDisposedException) { }
            try { oldListener?.Dispose(); } catch (SocketException) { } catch (ObjectDisposedException) { }

            streamHub.DisconnectAll("bridge-stopped");

            var snapshot = new List<ActiveConnection>(connections.Values);
            foreach (ActiveConnection conn in snapshot)
            {
                conn.ForceAbort();
            }

            var waitTasks = new List<Task>();
            if (oldAccept != null) waitTasks.Add(oldAccept);
            if (oldPrune != null) waitTasks.Add(oldPrune);
            if (waitTasks.Count > 0)
            {
                try
                {
                    await Task.WhenAll(waitTasks).WaitAsync(TimeSpan.FromMilliseconds(500)).ConfigureAwait(false);
                }
                catch (TimeoutException)
                {
                }
                catch (OperationCanceledException)
                {
                }
            }

            oldCert?.Dispose();
            oldCts?.Dispose();
        }

        private async Task AcceptLoopAsync(TcpListener tcp, X509Certificate2 cert, CancellationToken token)
        {
            while (!token.IsCancellationRequested && Volatile.Read(ref isListening) != 0)
            {
                TcpClient client;
                try
                {
                    client = await tcp.AcceptTcpClientAsync(token).ConfigureAwait(false);
                }
                catch (OperationCanceledException)
                {
                    break;
                }
                catch (ObjectDisposedException)
                {
                    break;
                }
                catch (SocketException)
                {
                    if (token.IsCancellationRequested || Volatile.Read(ref isListening) == 0) break;
                    continue;
                }

                if (connections.Count >= Math.Max(1, options.MaxTotalConnections))
                {
                    try { client.Close(); client.Dispose(); } catch (IOException) { } catch (ObjectDisposedException) { }
                    WriteAudit("", "", "connection", "safe", RemoteRiskTier.ReadOnly, RemoteOutcome.Busy, "max-connections-reached");
                    continue;
                }

                var conn = new ActiveConnection(Guid.NewGuid().ToString("N"), client, token);
                connections[conn.Id] = conn;
                _ = Task.Run(() => HandleConnectionAsync(conn, client, cert));
            }
        }

        private async Task PruneLoopAsync(CancellationToken token)
        {
            try
            {
                while (!token.IsCancellationRequested)
                {
                    await Task.Delay(options.ReplayPruneInterval, token).ConfigureAwait(false);
                    replayRing?.Prune();
                }
            }
            catch (OperationCanceledException)
            {
            }
        }

        private async Task HandleConnectionAsync(ActiveConnection conn, TcpClient client, X509Certificate2 cert)
        {
            SslStream? ssl = null;
            try
            {
                client.NoDelay = true;
                ssl = new SslStream(client.GetStream(), false);
                conn.AttachSslStream(ssl);

                using (var handshakeCts = CancellationTokenSource.CreateLinkedTokenSource(conn.Token))
                {
                    handshakeCts.CancelAfter(options.HandshakeTimeout);
                    var authOptions = new SslServerAuthenticationOptions
                    {
                        ServerCertificate = cert,
                        ClientCertificateRequired = false,
                        EnabledSslProtocols = SslProtocols.Tls12 | SslProtocols.Tls13,
                        CertificateRevocationCheckMode = X509RevocationMode.NoCheck,
                    };
                    await ssl.AuthenticateAsServerAsync(authOptions, handshakeCts.Token).ConfigureAwait(false);
                }

                (byte[] Payload, RemoteStreamCompression Compression)? frame;
                using (var readCts = CancellationTokenSource.CreateLinkedTokenSource(conn.Token))
                {
                    readCts.CancelAfter(options.RequestReadTimeout);
                    frame = await RemoteWireFraming.ReadFrameAsync(
                        ssl,
                        RemoteWireFraming.MaxWireFrameBytes,
                        RemoteWireFraming.MaxDecompressedFrameBytes,
                        readCts.Token).ConfigureAwait(false);
                }

                if (frame == null) return;

                byte[] rawPayload = frame.Value.Payload;
                RemoteStreamCompression replyCompression = frame.Value.Compression;

                RemoteWireRequest? request;
                try
                {
                    request = JsonSerializer.Deserialize<RemoteWireRequest>(rawPayload, RemoteJson.Options);
                }
                catch (JsonException)
                {
                    await WriteResponseAsync(conn, "", RemoteOutcome.BadArgument, "invalid-json", replyCompression).ConfigureAwait(false);
                    return;
                }

                if (request == null || string.IsNullOrWhiteSpace(request.Endpoint))
                {
                    await WriteResponseAsync(conn, "", RemoteOutcome.BadArgument, "endpoint-required", replyCompression).ConfigureAwait(false);
                    return;
                }

                string endpoint = request.Endpoint.Trim().ToLowerInvariant();
                switch (endpoint)
                {
                    case RemoteBridgeEndpoints.Pair:
                        await HandlePairAsync(conn, request, replyCompression).ConfigureAwait(false);
                        break;
                    case RemoteBridgeEndpoints.Health:
                        await HandleHealthAsync(conn, request, replyCompression).ConfigureAwait(false);
                        break;
                    case RemoteBridgeEndpoints.Command:
                        await HandleCommandAsync(conn, request, rawPayload, replyCompression).ConfigureAwait(false);
                        break;
                    case RemoteBridgeEndpoints.Stream:
                        await HandleStreamAsync(conn, request).ConfigureAwait(false);
                        break;
                    default:
                        await WriteResponseAsync(conn, endpoint, RemoteOutcome.BadArgument, "unknown-endpoint", replyCompression).ConfigureAwait(false);
                        break;
                }
            }
            catch (AuthenticationException)
            {
                WriteAudit("", "", "tls", "safe", RemoteRiskTier.ReadOnly, RemoteOutcome.SealedFailed, "tls-handshake-failed");
            }
            catch (InvalidDataException ex)
            {
                WriteAudit("", "", "frame", "safe", RemoteRiskTier.ReadOnly, RemoteOutcome.BadArgument, ex.Message);
            }
            catch (OperationCanceledException)
            {
            }
            catch (IOException)
            {
            }
            catch (SocketException)
            {
            }
            catch (ObjectDisposedException)
            {
            }
            finally
            {
                connections.TryRemove(conn.Id, out ActiveConnection? _);
                ReleaseDeviceSlot(conn);
                if (conn.IsStream)
                {
                    Interlocked.Decrement(ref activeStreams);
                }
                conn.Dispose();
            }
        }

        private async Task HandlePairAsync(ActiveConnection conn, RemoteWireRequest request, RemoteStreamCompression compression)
        {
            RemoteBridgeConfig config = configStore.Load().Config;
            if (!config.Enabled)
            {
                WriteAudit(request.Pair?.DeviceId ?? "", request.Pair?.DeviceName ?? "", "pair", "writes-user-data", RemoteRiskTier.LocalOnly, RemoteOutcome.NotPermitted, "listening-is-off");
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Pair, RemoteOutcome.NotPermitted, "listening-is-off", compression).ConfigureAwait(false);
                return;
            }

            if (request.Pair == null)
            {
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Pair, RemoteOutcome.BadArgument, "pair-payload-required", compression).ConfigureAwait(false);
                return;
            }

            RemotePairingResult result = pairingService.CompletePairing(request.Pair);
            WriteAudit(
                request.Pair.DeviceId,
                request.Pair.DeviceName,
                "pair",
                "writes-user-data",
                RemoteRiskTier.LocalOnly,
                result.Outcome,
                result.Reason);

            if (result.SilentDrop)
            {
                conn.ForceAbort();
                return;
            }

            var response = new RemoteWireResponse
            {
                Endpoint = RemoteBridgeEndpoints.Pair,
                Ok = result.Succeeded,
                Outcome = result.Outcome,
                ExitCode = RemoteOutcomes.ExitCodeOf(result.Outcome),
                Reason = result.Reason,
                PairResult = result,
            };
            await conn.WriteJsonSafeAsync(response, compression, conn.Token).ConfigureAwait(false);
        }

        private async Task HandleHealthAsync(ActiveConnection conn, RemoteWireRequest request, RemoteStreamCompression compression)
        {
            RemoteBridgeConfig config = configStore.Load().Config;
            if (!config.Enabled)
            {
                WriteAudit(request.Auth?.Envelope?.ControllerDeviceId ?? "", "", "health", "safe", RemoteRiskTier.ReadOnly, RemoteOutcome.NotPermitted, "listening-is-off");
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Health, RemoteOutcome.NotPermitted, "listening-is-off", compression).ConfigureAwait(false);
                return;
            }

            RemoteAuthResult auth = RemoteRequestAuthenticator.Authenticate(config, request.Auth);
            if (!auth.Authenticated || auth.Device == null)
            {
                WriteAudit(auth.DeviceId, "", "health", "safe", RemoteRiskTier.ReadOnly, auth.Outcome, auth.Reason);
                if (auth.SilentDrop)
                {
                    conn.ForceAbort();
                    return;
                }
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Health, auth.Outcome, auth.Reason, compression).ConfigureAwait(false);
                return;
            }

            RemoteCommandEnvelope envelope = request.Auth!.Envelope;
            if (!IsTimestampFresh(envelope.IssuedAtUtc, envelope.TtlSeconds, out string freshnessReason))
            {
                WriteAudit(auth.DeviceId, auth.Device.DeviceName, "health", "safe", RemoteRiskTier.ReadOnly, RemoteOutcome.Expired, freshnessReason);
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Health, RemoteOutcome.Expired, freshnessReason, compression).ConfigureAwait(false);
                return;
            }

            var health = new RemoteHealthStatus
            {
                Listening = IsListening,
                BoundPort = BoundPort,
                CertSha256Fingerprint = CertSha256Fingerprint,
                SpkiSha256Fingerprint = SpkiSha256Fingerprint,
                ActiveConnections = ActiveConnectionCount,
                ActiveStreams = ActiveStreamCount,
                ServerTimeUtc = clock(),
                DriveOfflineQueueStatus = driveFallback?.GetStatus(),
            };

            WriteAudit(auth.DeviceId, auth.Device.DeviceName, "health", "safe", RemoteRiskTier.ReadOnly, RemoteOutcome.Done, "ok");
            var response = new RemoteWireResponse
            {
                Endpoint = RemoteBridgeEndpoints.Health,
                Ok = true,
                Outcome = RemoteOutcome.Done,
                ExitCode = RemoteOutcomes.ExitCodeOf(RemoteOutcome.Done),
                Reason = "ok",
                Health = health,
            };
            await conn.WriteJsonSafeAsync(response, compression, conn.Token).ConfigureAwait(false);
        }

        private async Task HandleCommandAsync(
            ActiveConnection conn,
            RemoteWireRequest request,
            byte[] rawPayload,
            RemoteStreamCompression compression)
        {
            RemoteBridgeConfig config = configStore.Load().Config;
            if (!config.Enabled)
            {
                WriteAudit(request.Command?.Envelope?.ControllerDeviceId ?? "", "", "command", "unknown", RemoteRiskTier.LocalOnly, RemoteOutcome.NotPermitted, "listening-is-off");
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Command, RemoteOutcome.NotPermitted, "listening-is-off", compression).ConfigureAwait(false);
                return;
            }

            if (request.Command == null || request.Command.Envelope == null)
            {
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Command, RemoteOutcome.BadArgument, "command-payload-required", compression).ConfigureAwait(false);
                return;
            }

            RemoteCommandEnvelope envelope = request.Command.Envelope;
            byte[] envelopeBytes = JsonSerializer.SerializeToUtf8Bytes(envelope, RemoteJson.Options);
            if (envelopeBytes.Length > RemoteWireFraming.MaxCommandPayloadBytes ||
                rawPayload.Length > RemoteWireFraming.MaxWireFrameBytes)
            {
                WriteAudit(envelope.ControllerDeviceId, "", envelope.Verb, "unknown", RemoteRiskTier.LocalOnly, RemoteOutcome.BadArgument, "payload-too-large");
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Command, RemoteOutcome.BadArgument, "payload-too-large", compression).ConfigureAwait(false);
                return;
            }

            RemoteAuthResult auth = RemoteRequestAuthenticator.Authenticate(config, request.Command);
            if (!auth.Authenticated || auth.Device == null)
            {
                WriteAudit(auth.DeviceId, "", envelope.Verb, "unknown", RemoteRiskTier.LocalOnly, auth.Outcome, auth.Reason);
                if (auth.SilentDrop)
                {
                    conn.ForceAbort();
                    return;
                }
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Command, auth.Outcome, auth.Reason, compression).ConfigureAwait(false);
                return;
            }

            if (!TryAcquireDeviceSlot(conn, auth.DeviceId))
            {
                WriteAudit(auth.DeviceId, auth.Device.DeviceName, envelope.Verb, "unknown", RemoteRiskTier.LocalOnly, RemoteOutcome.Busy, "device-connection-cap-exceeded");
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Command, RemoteOutcome.Busy, "device-connection-cap-exceeded", compression).ConfigureAwait(false);
                return;
            }

            if (replayRing != null)
            {
                RemoteReplayCheck replay = replayRing.Check(auth.DeviceId, envelope.RequestId, envelope.IssuedAtUtc, envelope.TtlSeconds);
                if (replay.Verdict == RemoteReplayVerdict.Duplicate && replay.StoredResult != null)
                {
                    WriteAudit(auth.DeviceId, auth.Device.DeviceName, envelope.Verb, "unknown", RemoteRiskTier.LocalOnly, replay.StoredResult.Outcome, "replay-duplicate");
                    await WriteCommandResponseAsync(conn, replay.StoredResult, compression).ConfigureAwait(false);
                    return;
                }
                if (replay.Verdict == RemoteReplayVerdict.Expired || replay.Verdict == RemoteReplayVerdict.FromFuture)
                {
                    string reason = replay.Verdict == RemoteReplayVerdict.FromFuture ? "request-from-future" : "request-expired";
                    RemoteCommandResult expired = RemoteCommandResult.Create(envelope.RequestId, RemoteOutcome.Expired, reason);
                    WriteAudit(auth.DeviceId, auth.Device.DeviceName, envelope.Verb, "unknown", RemoteRiskTier.LocalOnly, expired.Outcome, reason);
                    await WriteCommandResponseAsync(conn, expired, compression).ConfigureAwait(false);
                    return;
                }
            }
            else if (!IsTimestampFresh(envelope.IssuedAtUtc, envelope.TtlSeconds, out string freshnessReason))
            {
                RemoteCommandResult expired = RemoteCommandResult.Create(envelope.RequestId, RemoteOutcome.Expired, freshnessReason);
                WriteAudit(auth.DeviceId, auth.Device.DeviceName, envelope.Verb, "unknown", RemoteRiskTier.LocalOnly, expired.Outcome, freshnessReason);
                await WriteCommandResponseAsync(conn, expired, compression).ConfigureAwait(false);
                return;
            }

            RemotePermissionDecision decision = RemotePermissionEvaluator.Evaluate(config, envelope, true);
            RemoteCommandResult result;
            if (decision.Kind == RemoteDecisionKind.Refuse)
            {
                result = RemoteCommandResult.Create(envelope.RequestId, decision.Outcome, decision.Reason);
            }
            else if (commandHandler != null)
            {
                result = await commandHandler(envelope, auth.Device, conn.Token).ConfigureAwait(false);
            }
            else
            {
                result = ExecuteBuiltInSafeVerb(envelope);
            }

            result = ClampCommandResultData(result);
            replayRing?.Record(auth.DeviceId, envelope.RequestId, envelope.IssuedAtUtc, envelope.TtlSeconds, result);
            auditLog.Append(auditLog.BuildEntry(auth.Device, envelope, decision, result));
            await WriteCommandResponseAsync(conn, result, compression).ConfigureAwait(false);
        }

        private async Task HandleStreamAsync(ActiveConnection conn, RemoteWireRequest request)
        {
            RemoteBridgeConfig config = configStore.Load().Config;
            if (!config.Enabled)
            {
                WriteAudit(request.Stream?.Auth?.Envelope?.ControllerDeviceId ?? "", "", "stream", "reads-user-data", RemoteRiskTier.ReadOnly, RemoteOutcome.NotPermitted, "listening-is-off");
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Stream, RemoteOutcome.NotPermitted, "listening-is-off", RemoteStreamCompression.None).ConfigureAwait(false);
                return;
            }

            if (request.Stream == null || request.Stream.Auth == null || request.Stream.Auth.Envelope == null)
            {
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Stream, RemoteOutcome.BadArgument, "stream-payload-required", RemoteStreamCompression.None).ConfigureAwait(false);
                return;
            }

            RemoteAuthResult auth = RemoteRequestAuthenticator.Authenticate(config, request.Stream.Auth);
            if (!auth.Authenticated || auth.Device == null)
            {
                WriteAudit(auth.DeviceId, "", "stream", "reads-user-data", RemoteRiskTier.ReadOnly, auth.Outcome, auth.Reason);
                if (auth.SilentDrop)
                {
                    conn.ForceAbort();
                    return;
                }
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Stream, auth.Outcome, auth.Reason, RemoteStreamCompression.None).ConfigureAwait(false);
                return;
            }

            RemoteCommandEnvelope authEnvelope = request.Stream.Auth.Envelope;
            if (!IsTimestampFresh(authEnvelope.IssuedAtUtc, authEnvelope.TtlSeconds, out string freshnessReason))
            {
                WriteAudit(auth.DeviceId, auth.Device.DeviceName, "stream", "reads-user-data", RemoteRiskTier.ReadOnly, RemoteOutcome.Expired, freshnessReason);
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Stream, RemoteOutcome.Expired, freshnessReason, RemoteStreamCompression.None).ConfigureAwait(false);
                return;
            }

            if (RemotePermissionEvaluator.EffectiveGrant(config, auth.Device, RemoteRiskTier.ReadOnly) != RemoteGrantLevel.Always)
            {
                WriteAudit(auth.DeviceId, auth.Device.DeviceName, "stream", "reads-user-data", RemoteRiskTier.ReadOnly, RemoteOutcome.NotPermitted, "no-grant");
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Stream, RemoteOutcome.NotPermitted, "no-grant", RemoteStreamCompression.None).ConfigureAwait(false);
                return;
            }

            if (!RemoteStreamCodec.TryParseCompression(request.Stream.Compression, out RemoteStreamCompression compression))
            {
                WriteAudit(auth.DeviceId, auth.Device.DeviceName, "stream", "reads-user-data", RemoteRiskTier.ReadOnly, RemoteOutcome.BadArgument, "invalid-compression");
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Stream, RemoteOutcome.BadArgument, "invalid-compression", RemoteStreamCompression.None).ConfigureAwait(false);
                return;
            }

            if (!TryAcquireDeviceSlot(conn, auth.DeviceId))
            {
                WriteAudit(auth.DeviceId, auth.Device.DeviceName, "stream", "reads-user-data", RemoteRiskTier.ReadOnly, RemoteOutcome.Busy, "device-connection-cap-exceeded");
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Stream, RemoteOutcome.Busy, "device-connection-cap-exceeded", RemoteStreamCompression.None).ConfigureAwait(false);
                return;
            }

            RemoteStreamSubscription subscription;
            try
            {
                subscription = streamHub.Subscribe(
                    auth.DeviceId,
                    request.Stream.Topics,
                    request.Stream.SinceSeq,
                    compression,
                    () => conn.ForceAbort());
            }
            catch (ArgumentException ex)
            {
                WriteAudit(auth.DeviceId, auth.Device.DeviceName, "stream", "reads-user-data", RemoteRiskTier.ReadOnly, RemoteOutcome.BadArgument, ex.Message);
                await WriteResponseAsync(conn, RemoteBridgeEndpoints.Stream, RemoteOutcome.BadArgument, "invalid-topics", RemoteStreamCompression.None).ConfigureAwait(false);
                return;
            }

            conn.IsStream = true;
            Interlocked.Increment(ref activeStreams);
            WriteAudit(auth.DeviceId, auth.Device.DeviceName, "stream", "reads-user-data", RemoteRiskTier.ReadOnly, RemoteOutcome.Done, "subscribed");

            using (subscription)
            using (var streamCts = CancellationTokenSource.CreateLinkedTokenSource(conn.Token, subscription.CancellationToken))
            {
                Task readerTask = Task.Run(() => DrainStreamClientReadsAsync(conn.SslStream, streamCts));
                Task accessTask = WatchStreamAccessAsync(auth.DeviceId, auth.Device.DeviceName, streamCts.Token);
                try
                {
                    await PumpStreamFramesAsync(conn, subscription, compression, streamCts.Token).ConfigureAwait(false);
                }
                finally
                {
                    streamHub.Unsubscribe(subscription.SubscriptionId);
                    try { streamCts.Cancel(); } catch (ObjectDisposedException) { }
                    try { await readerTask.WaitAsync(TimeSpan.FromMilliseconds(200)).ConfigureAwait(false); } catch (TimeoutException) { } catch (OperationCanceledException) { }
                    try { await accessTask.WaitAsync(TimeSpan.FromMilliseconds(200)).ConfigureAwait(false); } catch (TimeoutException) { } catch (OperationCanceledException) { }
                }
            }
        }

        /// <summary>
        /// Drops a live stream once the device may no longer read: a switch to strict or a lowered grant holds for open
        /// streams too (REMOTE-CONTROL rule 37). The file is polled, so a change made by another process counts as well.
        /// </summary>
        private async Task WatchStreamAccessAsync(string deviceId, string deviceName, CancellationToken ct)
        {
            TimeSpan interval = options.StreamAccessCheckInterval > TimeSpan.Zero ? options.StreamAccessCheckInterval : TimeSpan.FromSeconds(1);
            while (!ct.IsCancellationRequested)
            {
                await Task.Delay(interval, ct).ConfigureAwait(false);
                RemoteConfigLoadResult loaded = configStore.Load();
                // A file that cannot be read this moment decides nothing; the next round reads it again.
                if (loaded.Status != RemoteConfigLoadStatus.Ok) continue;
                EnrolledDeviceRecord? device = loaded.Config.FindDevice(deviceId);
                if (device != null && RemotePermissionEvaluator.EffectiveGrant(loaded.Config, device, RemoteRiskTier.ReadOnly) == RemoteGrantLevel.Always) continue;

                // Several streams of one device each run this check; only the one that closes something writes the audit line.
                if (!ct.IsCancellationRequested && streamHub.DisconnectDevice(deviceId, "no-grant") > 0)
                {
                    WriteAudit(deviceId, deviceName, "stream", "reads-user-data", RemoteRiskTier.ReadOnly, RemoteOutcome.NotPermitted, "no-grant");
                }
                return;
            }
        }

        private async Task PumpStreamFramesAsync(
            ActiveConnection conn,
            RemoteStreamSubscription subscription,
            RemoteStreamCompression compression,
            CancellationToken ct)
        {
            TimeSpan heartbeat = options.HeartbeatInterval;
            bool useHeartbeat = heartbeat > TimeSpan.Zero;

            while (!ct.IsCancellationRequested)
            {
                if (!useHeartbeat)
                {
                    if (!await subscription.Reader.WaitToReadAsync(ct).ConfigureAwait(false)) break;
                    while (subscription.Reader.TryRead(out RemoteStreamFrame? frame))
                    {
                        await conn.WriteJsonSafeAsync(frame, compression, ct).ConfigureAwait(false);
                    }
                    continue;
                }

                ValueTask<bool> waitRead = subscription.Reader.WaitToReadAsync(ct);
                if (waitRead.IsCompletedSuccessfully)
                {
                    if (!waitRead.Result) break;
                    while (subscription.Reader.TryRead(out RemoteStreamFrame? frame))
                    {
                        await conn.WriteJsonSafeAsync(frame, compression, ct).ConfigureAwait(false);
                    }
                    continue;
                }

                Task<bool> readTask = waitRead.AsTask();
                using (var delayCts = CancellationTokenSource.CreateLinkedTokenSource(ct))
                {
                    Task delayTask = Task.Delay(heartbeat, delayCts.Token);
                    Task completed = await Task.WhenAny(readTask, delayTask).ConfigureAwait(false);
                    if (completed == readTask)
                    {
                        delayCts.Cancel();
                        bool hasData = await readTask.ConfigureAwait(false);
                        if (!hasData) break;
                        while (subscription.Reader.TryRead(out RemoteStreamFrame? frame))
                        {
                            await conn.WriteJsonSafeAsync(frame, compression, ct).ConfigureAwait(false);
                        }
                    }
                    else
                    {
                        if (ct.IsCancellationRequested) break;
                        var ping = new RemoteStreamFrame
                        {
                            Type = "ping",
                            TimestampUtc = clock(),
                        };
                        await conn.WriteJsonSafeAsync(ping, compression, ct).ConfigureAwait(false);

                        // Finish draining the pending WaitToReadAsync before issuing a new one.
                        while (!readTask.IsCompleted && !ct.IsCancellationRequested)
                        {
                            using (var hbCts = CancellationTokenSource.CreateLinkedTokenSource(ct))
                            {
                                Task nextBeat = Task.Delay(heartbeat, hbCts.Token);
                                Task done = await Task.WhenAny(readTask, nextBeat).ConfigureAwait(false);
                                if (done == readTask)
                                {
                                    hbCts.Cancel();
                                    break;
                                }
                                if (ct.IsCancellationRequested) break;
                                await conn.WriteJsonSafeAsync(new RemoteStreamFrame
                                {
                                    Type = "ping",
                                    TimestampUtc = clock(),
                                }, compression, ct).ConfigureAwait(false);
                            }
                        }

                        if (readTask.IsCompleted && !ct.IsCancellationRequested)
                        {
                            bool hasData = await readTask.ConfigureAwait(false);
                            if (!hasData) break;
                            while (subscription.Reader.TryRead(out RemoteStreamFrame? frame))
                            {
                                await conn.WriteJsonSafeAsync(frame, compression, ct).ConfigureAwait(false);
                            }
                        }
                    }
                }
            }
        }

        private static async Task DrainStreamClientReadsAsync(SslStream? ssl, CancellationTokenSource streamCts)
        {
            if (ssl == null) return;
            try
            {
                while (!streamCts.IsCancellationRequested)
                {
                    var frame = await RemoteWireFraming.ReadFrameAsync(
                        ssl,
                        RemoteWireFraming.MaxWireFrameBytes,
                        RemoteWireFraming.MaxDecompressedFrameBytes,
                        streamCts.Token).ConfigureAwait(false);
                    if (frame == null) break;

                    try
                    {
                        using (JsonDocument doc = JsonDocument.Parse(frame.Value.Payload))
                        {
                            if (doc.RootElement.ValueKind == JsonValueKind.Object &&
                                doc.RootElement.TryGetProperty("type", out JsonElement typeEl) &&
                                typeEl.ValueKind == JsonValueKind.String &&
                                string.Equals(typeEl.GetString(), "unsubscribe", StringComparison.OrdinalIgnoreCase))
                            {
                                break;
                            }
                        }
                    }
                    catch (JsonException)
                    {
                        break;
                    }
                }
            }
            catch (OperationCanceledException)
            {
            }
            catch (InvalidDataException)
            {
            }
            catch (IOException)
            {
            }
            catch (SocketException)
            {
            }
            catch (ObjectDisposedException)
            {
            }
            finally
            {
                try { if (!streamCts.IsCancellationRequested) streamCts.Cancel(); } catch (ObjectDisposedException) { }
            }
        }

        private RemoteCommandResult ExecuteBuiltInSafeVerb(RemoteCommandEnvelope envelope)
        {
            string verb = RemoteCommandCatalog.NormalizeVerb(envelope.Verb);
            if (string.Equals(verb, "status", StringComparison.Ordinal))
            {
                var payload = new
                {
                    listening = IsListening,
                    boundPort = BoundPort,
                    activeConnections = ActiveConnectionCount,
                    activeStreams = ActiveStreamCount,
                    certSha256Fingerprint = CertSha256Fingerprint,
                    driveOfflineQueueStatus = driveFallback?.GetStatus(),
                };
                return RemoteCommandResult.Create(
                    envelope.RequestId,
                    RemoteOutcome.Done,
                    "ok",
                    JsonSerializer.Serialize(payload, RemoteJson.Options));
            }
            if (string.Equals(verb, "version", StringComparison.Ordinal))
            {
                var payload = new { protocolVersion = RemoteWireFraming.ProtocolVersion, cliVersion = "1.0" };
                return RemoteCommandResult.Create(
                    envelope.RequestId,
                    RemoteOutcome.Done,
                    "ok",
                    JsonSerializer.Serialize(payload, RemoteJson.Options));
            }
            if (string.Equals(verb, "commands", StringComparison.Ordinal))
            {
                var names = new List<string>();
                foreach (RemoteVerbSpec spec in RemoteCommandCatalog.All)
                {
                    if (spec.IsRemote) names.Add(spec.Name);
                }
                return RemoteCommandResult.Create(
                    envelope.RequestId,
                    RemoteOutcome.Done,
                    "ok",
                    JsonSerializer.Serialize(new { verbs = names }, RemoteJson.Options));
            }
            return RemoteCommandResult.Create(envelope.RequestId, RemoteOutcome.Refused, "dispatcher-not-wired");
        }

        private static RemoteCommandResult ClampCommandResultData(RemoteCommandResult result)
        {
            if (string.IsNullOrEmpty(result.Data)) return result;
            byte[] utf8 = Encoding.UTF8.GetBytes(result.Data);
            if (utf8.Length <= RemoteWireFraming.MaxCommandPayloadBytes) return result;
            return RemoteCommandResult.Create(result.RequestId, RemoteOutcome.Refused, "response-too-large");
        }

        private bool IsTimestampFresh(DateTimeOffset issuedAtUtc, int ttlSeconds, out string reason)
        {
            DateTimeOffset now = clock();
            if (ttlSeconds <= 0 || RemoteReplayRingStore.WindowEnd(issuedAtUtc, ttlSeconds) < now)
            {
                reason = "request-expired";
                return false;
            }
            if (issuedAtUtc > now.AddSeconds(RemoteReplayRingStore.ClockSkewSeconds))
            {
                reason = "request-from-future";
                return false;
            }
            reason = "";
            return true;
        }

        private bool TryAcquireDeviceSlot(ActiveConnection conn, string deviceId)
        {
            lock (deviceCountGate)
            {
                deviceConnectionCounts.TryGetValue(deviceId, out int current);
                if (current >= Math.Max(1, options.MaxConnectionsPerDevice)) return false;
                deviceConnectionCounts[deviceId] = current + 1;
                conn.SetDeviceId(deviceId);
                conn.CountedForDevice = true;
                return true;
            }
        }

        private void ReleaseDeviceSlot(ActiveConnection conn)
        {
            if (!conn.CountedForDevice) return;
            string deviceId = conn.DeviceId;
            if (deviceId.Length == 0) return;
            lock (deviceCountGate)
            {
                if (deviceConnectionCounts.TryGetValue(deviceId, out int current))
                {
                    if (current <= 1) deviceConnectionCounts.Remove(deviceId);
                    else deviceConnectionCounts[deviceId] = current - 1;
                }
                conn.CountedForDevice = false;
            }
        }

        private void OnDeviceRevoked(object? sender, RemoteDeviceRevokedEventArgs e)
        {
            streamHub.DisconnectDevice(e.DeviceId, "device-revoked");
            foreach (ActiveConnection conn in connections.Values)
            {
                if (string.Equals(conn.DeviceId, e.DeviceId, StringComparison.Ordinal))
                {
                    conn.ForceAbort();
                }
            }
        }

        private Task WriteResponseAsync(
            ActiveConnection conn,
            string endpoint,
            RemoteOutcome outcome,
            string reason,
            RemoteStreamCompression compression)
        {
            var response = new RemoteWireResponse
            {
                Endpoint = endpoint,
                Ok = outcome == RemoteOutcome.Done,
                Outcome = outcome,
                ExitCode = RemoteOutcomes.ExitCodeOf(outcome),
                Reason = reason,
            };
            return conn.WriteJsonSafeAsync(response, compression, conn.Token);
        }

        private Task WriteCommandResponseAsync(
            ActiveConnection conn,
            RemoteCommandResult result,
            RemoteStreamCompression compression)
        {
            var response = new RemoteWireResponse
            {
                Endpoint = RemoteBridgeEndpoints.Command,
                Ok = result.Outcome == RemoteOutcome.Done,
                Outcome = result.Outcome,
                ExitCode = result.ExitCode,
                Reason = result.Reason,
                CommandResult = result,
            };
            return conn.WriteJsonSafeAsync(response, compression, conn.Token);
        }

        private void WriteAudit(
            string deviceId,
            string deviceName,
            string verb,
            string riskClass,
            RemoteRiskTier tier,
            RemoteOutcome outcome,
            string reason)
        {
            auditLog.Append(new RemoteAuditEntry
            {
                TimeUtc = clock(),
                DeviceId = deviceId,
                DeviceName = deviceName,
                Verb = verb,
                RiskClass = riskClass,
                Tier = tier,
                Outcome = outcome,
                ExitCode = RemoteOutcomes.ExitCodeOf(outcome),
                Reason = reason,
            });
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref disposed, 1) != 0) return;
            pairingService.DeviceRevoked -= OnDeviceRevoked;
            StopAsync().GetAwaiter().GetResult();
        }
    }
}
