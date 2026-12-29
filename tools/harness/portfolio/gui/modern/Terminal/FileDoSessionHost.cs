#nullable enable
using System;
using System.Globalization;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Feedback recorded after sending a message to a FileDO host-backed session.
    /// </summary>
    public sealed class FileDoMessageDeliveryFeedback
    {
        public FileDoMessageDeliveryFeedback(
            string hostSessionId,
            bool ok,
            string deliveryMode,
            string sessionState,
            string text,
            string sender,
            string reason,
            string error,
            DateTimeOffset timestampUtc)
        {
            HostSessionId = hostSessionId ?? string.Empty;
            Ok = ok;
            DeliveryMode = deliveryMode ?? string.Empty;
            SessionState = sessionState ?? string.Empty;
            Text = text ?? string.Empty;
            Sender = sender ?? string.Empty;
            Reason = reason ?? string.Empty;
            Error = error ?? string.Empty;
            TimestampUtc = timestampUtc;
        }

        public string HostSessionId { get; }
        public bool Ok { get; }
        public string DeliveryMode { get; }
        public string SessionState { get; }
        public string Text { get; }
        public string Sender { get; }
        public string Reason { get; }
        public string Error { get; }
        public DateTimeOffset TimestampUtc { get; }
    }

    /// <summary>
    /// Authoritative host state snapshot observed while polling or controlling a FileDO host session.
    /// </summary>
    public sealed class FileDoHostStateSnapshot
    {
        public FileDoHostStateSnapshot(
            string hostSessionId,
            string hostState,
            int? exitCode,
            string stopReason,
            string logPath,
            DateTimeOffset observedAtUtc)
        {
            HostSessionId = hostSessionId ?? string.Empty;
            HostState = hostState ?? string.Empty;
            ExitCode = exitCode;
            StopReason = stopReason ?? string.Empty;
            LogPath = logPath ?? string.Empty;
            ObservedAtUtc = observedAtUtc;
        }

        public string HostSessionId { get; }
        public string HostState { get; }
        public int? ExitCode { get; }
        public string StopReason { get; }
        public string LogPath { get; }
        public DateTimeOffset ObservedAtUtc { get; }
    }

    /// <summary>
    /// Metadata and control contract implemented by FileDO session-host-backed <see cref="IConPtyHost"/> instances.
    /// </summary>
    public interface IFileDoManagedHost : IExternalControllableTerminalHost
    {
        string HostState { get; }
        string StopReason { get; }
        long OutputOffset { get; }
        FileDoMessageDeliveryFeedback? LastMessageDelivery { get; }

        event EventHandler<FileDoMessageDeliveryFeedback>? MessageDelivered;
        event EventHandler<FileDoHostStateSnapshot>? HostStateObserved;

        Task<FileDoMessageDeliveryFeedback> SendMessageAsync(
            string text,
            string? sender = null,
            CancellationToken cancellationToken = default);

        Task<FileDoSessionInterruptResult> InterruptAsync(CancellationToken cancellationToken = default);

        Task<FileDoSessionStopResult> StopSessionAsync(
            string? grace = null,
            CancellationToken cancellationToken = default);

        Task<int> PollOutputOnceAsync(CancellationToken cancellationToken = default);

        void ApplyExternalRecord(FileDoSessionRecord record);
    }

    /// <summary>
    /// Launch or attach options for <see cref="FileDoSessionHost"/>.
    /// </summary>
    public sealed class FileDoSessionHostOptions
    {
        public string? ExistingSessionId { get; set; }
        public FileDoSessionRecord? ExistingSession { get; set; }
        public FileDoSessionStartRequest? StartRequest { get; set; }
        public string DefaultSender { get; set; } = "owner";
        public TimeSpan PollInterval { get; set; } = TimeSpan.FromMilliseconds(250);
        public int OutputReadMaxBytes { get; set; } = 65536;
        public long InitialOutputOffset { get; set; } = 0;
        public TimeSpan DefaultStopGrace { get; set; } = TimeSpan.FromSeconds(5);
        public bool EnableBackgroundPolling { get; set; } = true;
    }

    /// <summary>
    /// <see cref="IConPtyHost"/> adapter backed by the shared FileDO session host.
    /// <see cref="Dispose"/> only detaches (stops local polling without stopping the host session).
    /// </summary>
    public sealed class FileDoSessionHost : IFileDoManagedHost
    {
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);

        private readonly IFileDoSessionHostClient _client;
        private readonly FileDoSessionHostOptions _options;
        private readonly object _stateLock = new object();
        private readonly SemaphoreSlim _pollGate = new SemaphoreSlim(1, 1);
        private readonly TaskCompletionSource<int> _exitTcs = new TaskCompletionSource<int>(TaskCreationOptions.RunContinuationsAsynchronously);

        private CancellationTokenSource? _pollCts;
        private string _hostSessionId = string.Empty;
        private string _profile = string.Empty;
        private string _model = string.Empty;
        private string _logPath = string.Empty;
        private string _startedBy = string.Empty;
        private string _hostState = string.Empty;
        private string _stopReason = string.Empty;
        private long _outputOffset;
        private int _processId;
        private int _columns = 120;
        private int _rows = 30;
        private int? _exitCode;
        private bool _started;
        private bool _disposed;
        private int _exitEventRaised;
        private FileDoMessageDeliveryFeedback? _lastMessageDelivery;

        public FileDoSessionHost(IFileDoSessionHostClient client, FileDoSessionHostOptions options)
        {
            _client = client ?? throw new ArgumentNullException(nameof(client));
            _options = options ?? throw new ArgumentNullException(nameof(options));
            _outputOffset = options.InitialOutputOffset < 0 ? 0 : options.InitialOutputOffset;

            if (options.ExistingSession != null)
            {
                ApplySessionRecordLocked(options.ExistingSession);
            }
            else if (!string.IsNullOrWhiteSpace(options.ExistingSessionId))
            {
                _hostSessionId = options.ExistingSessionId.Trim();
            }
            else if (options.StartRequest != null)
            {
                _profile = options.StartRequest.Profile ?? string.Empty;
                _model = options.StartRequest.Model ?? string.Empty;
                _startedBy = options.StartRequest.Sender ?? string.Empty;
            }
        }

        public bool IsHostBacked => true;
        public bool DetachOnDispose => true;

        public int ProcessId
        {
            get { lock (_stateLock) { return _processId; } }
        }

        public bool IsRunning
        {
            get { lock (_stateLock) { return _started && !_exitCode.HasValue && !_disposed; } }
        }

        public int? ExitCode
        {
            get { lock (_stateLock) { return _exitCode; } }
        }

        public int Columns
        {
            get { lock (_stateLock) { return _columns; } }
        }

        public int Rows
        {
            get { lock (_stateLock) { return _rows; } }
        }

        public string HostSessionId
        {
            get { lock (_stateLock) { return _hostSessionId; } }
        }

        public string Profile
        {
            get { lock (_stateLock) { return _profile; } }
        }

        public string Model
        {
            get { lock (_stateLock) { return _model; } }
        }

        public string LogPath
        {
            get { lock (_stateLock) { return _logPath; } }
        }

        public string StartedBy
        {
            get { lock (_stateLock) { return _startedBy; } }
        }

        public string HostState
        {
            get { lock (_stateLock) { return _hostState; } }
        }

        public string StopReason
        {
            get { lock (_stateLock) { return _stopReason; } }
        }

        public long OutputOffset
        {
            get { lock (_stateLock) { return _outputOffset; } }
        }

        public FileDoMessageDeliveryFeedback? LastMessageDelivery
        {
            get { lock (_stateLock) { return _lastMessageDelivery; } }
        }

        public event EventHandler<byte[]>? OutputReceived;
        public event EventHandler<int>? Exited;
        public event EventHandler<FileDoMessageDeliveryFeedback>? MessageDelivered;
        public event EventHandler<FileDoHostStateSnapshot>? HostStateObserved;

        public void Start(ConPtyStartOptions options)
        {
            if (options == null)
            {
                throw new ArgumentNullException(nameof(options));
            }

            ConPtyNative.ValidateDimensions(options.Columns, options.Rows);

            bool attachMode;
            lock (_stateLock)
            {
                ThrowIfDisposed();
                if (_started)
                {
                    throw new InvalidOperationException("FileDO session host adapter has already been started.");
                }

                _columns = options.Columns;
                _rows = options.Rows;
                attachMode = _options.ExistingSession != null || !string.IsNullOrWhiteSpace(_options.ExistingSessionId);
            }

            if (attachMode)
            {
                lock (_stateLock)
                {
                    if (_options.ExistingSession != null)
                    {
                        ApplySessionRecordLocked(_options.ExistingSession);
                    }
                    else if (!string.IsNullOrWhiteSpace(_options.ExistingSessionId))
                    {
                        _hostSessionId = _options.ExistingSessionId.Trim();
                    }

                    if (string.IsNullOrWhiteSpace(_hostSessionId))
                    {
                        throw new InvalidOperationException("Cannot attach to a FileDO session without a session ID.");
                    }

                    _started = true;
                }
            }
            else
            {
                FileDoSessionStartRequest startReq = BuildStartRequest(options);
                FileDoSessionStartResult started = _client.StartSessionAsync(startReq, CancellationToken.None)
                    .ConfigureAwait(false)
                    .GetAwaiter()
                    .GetResult();

                string sessionId = started.Session?.Id ?? string.Empty;
                if (!started.Ok || string.IsNullOrWhiteSpace(sessionId))
                {
                    string reason = string.IsNullOrWhiteSpace(started.Reason) ? "start-failed" : started.Reason;
                    string detail = string.IsNullOrWhiteSpace(started.Error) ? "session start failed" : started.Error;
                    throw new InvalidOperationException($"FileDO session start failed ({reason}): {detail}");
                }

                lock (_stateLock)
                {
                    ThrowIfDisposed();
                    ApplySessionRecordLocked(started.Session!);
                    if (string.IsNullOrEmpty(_profile))
                    {
                        _profile = startReq.Profile;
                    }
                    if (string.IsNullOrEmpty(_model) && !string.IsNullOrWhiteSpace(startReq.Model))
                    {
                        _model = startReq.Model;
                    }
                    if (string.IsNullOrEmpty(_startedBy) && !string.IsNullOrWhiteSpace(startReq.Sender))
                    {
                        _startedBy = startReq.Sender;
                    }
                    _started = true;
                }
            }

            if (_options.EnableBackgroundPolling)
            {
                var cts = new CancellationTokenSource();
                lock (_stateLock)
                {
                    if (_disposed)
                    {
                        cts.Dispose();
                        return;
                    }
                    _pollCts = cts;
                }

                _ = Task.Run(() => BackgroundPollLoopAsync(cts.Token));
            }
        }

        public void WriteInput(byte[] data)
        {
            if (data == null)
            {
                throw new ArgumentNullException(nameof(data));
            }

            if (data.Length == 0)
            {
                return;
            }

            WriteInput(Utf8NoBom.GetString(data));
        }

        public void WriteInput(string text)
        {
            if (text == null)
            {
                throw new ArgumentNullException(nameof(text));
            }

            if (text.Length == 0)
            {
                return;
            }

            if (text.IndexOf('\u0003') >= 0)
            {
                SendCtrlC();
                text = text.Replace("\u0003", string.Empty, StringComparison.Ordinal);
            }

            string payload = text.TrimEnd('\r', '\n');
            if (payload.Length == 0)
            {
                return;
            }

            try
            {
                SendMessageAsync(payload, _options.DefaultSender, CancellationToken.None)
                    .ConfigureAwait(false)
                    .GetAwaiter()
                    .GetResult();
            }
            catch
            {
                // Delivery failure is captured in LastMessageDelivery / MessageDelivered.
            }
        }

        public void Resize(int columns, int rows)
        {
            ConPtyNative.ValidateDimensions(columns, rows);
            lock (_stateLock)
            {
                ThrowIfDisposed();
                _columns = columns;
                _rows = rows;
            }
        }

        public void SendCtrlC()
        {
            try
            {
                InterruptAsync(CancellationToken.None)
                    .ConfigureAwait(false)
                    .GetAwaiter()
                    .GetResult();
            }
            catch
            {
                // Interrupt errors are surfaced on the async API.
            }
        }

        public async Task<bool> WaitForExitAsync(TimeSpan timeout, CancellationToken cancellationToken = default)
        {
            if (_exitTcs.Task.IsCompleted)
            {
                return true;
            }

            if (timeout <= TimeSpan.Zero)
            {
                return _exitTcs.Task.IsCompleted;
            }

            using var delayCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            Task delayTask = Task.Delay(timeout, delayCts.Token);
            Task completed = await Task.WhenAny(_exitTcs.Task, delayTask).ConfigureAwait(false);
            if (completed == _exitTcs.Task)
            {
                delayCts.Cancel();
                return true;
            }

            cancellationToken.ThrowIfCancellationRequested();
            return false;
        }

        public async Task<bool> StopGracefullyAsync(
            TimeSpan gracefulTimeout,
            bool forceOnTimeout = false,
            CancellationToken cancellationToken = default)
        {
            _ = forceOnTimeout;
            if (!IsRunning)
            {
                return true;
            }

            string grace = FormatGraceSeconds(gracefulTimeout > TimeSpan.Zero ? gracefulTimeout : _options.DefaultStopGrace);
            FileDoSessionStopResult res = await StopSessionAsync(grace, cancellationToken).ConfigureAwait(false);
            return res.Ok;
        }

        public void Terminate(uint exitCode = 1)
        {
            string sessionId;
            lock (_stateLock)
            {
                if (_disposed || !_started || _exitCode.HasValue)
                {
                    return;
                }
                sessionId = _hostSessionId;
            }

            FileDoSessionStopResult? stopRes = null;
            if (sessionId.Length > 0)
            {
                try
                {
                    stopRes = _client.StopSessionAsync(sessionId, "1s", CancellationToken.None)
                        .ConfigureAwait(false)
                        .GetAwaiter()
                        .GetResult();
                }
                catch
                {
                    // Still mark local adapter terminated.
                }
            }

            CancelPoller();
            int resolvedExitCode = stopRes?.Session?.ExitCode ?? unchecked((int)exitCode);
            string resolvedState = !string.IsNullOrWhiteSpace(stopRes?.Session?.State)
                ? stopRes!.Session!.State
                : "ended";
            string stopReason = !string.IsNullOrWhiteSpace(stopRes?.Session?.StopReason)
                ? stopRes!.Session!.StopReason
                : "terminated";
            CompleteExit(resolvedExitCode, resolvedState, stopReason, stopRes?.Session?.LogPath);
        }

        public async Task<FileDoMessageDeliveryFeedback> SendMessageAsync(
            string text,
            string? sender = null,
            CancellationToken cancellationToken = default)
        {
            if (text == null)
            {
                throw new ArgumentNullException(nameof(text));
            }

            string sessionId;
            lock (_stateLock)
            {
                sessionId = _hostSessionId;
            }

            string effectiveSender = string.IsNullOrWhiteSpace(sender) ? _options.DefaultSender : sender.Trim();
            FileDoSessionMessageResult res = await _client.SendMessageAsync(sessionId, text, effectiveSender, cancellationToken)
                .ConfigureAwait(false);

            var feedback = new FileDoMessageDeliveryFeedback(
                sessionId,
                res.Ok,
                res.DeliveryMode,
                res.State,
                text,
                effectiveSender,
                res.Reason,
                res.Error,
                DateTimeOffset.UtcNow);

            FileDoHostStateSnapshot? stateSnapshot = null;
            lock (_stateLock)
            {
                _lastMessageDelivery = feedback;
                if (!string.IsNullOrWhiteSpace(res.State))
                {
                    _hostState = res.State;
                    stateSnapshot = new FileDoHostStateSnapshot(_hostSessionId, _hostState, _exitCode, _stopReason, _logPath, feedback.TimestampUtc);
                }
            }

            RaiseMessageDelivered(feedback);
            if (stateSnapshot != null)
            {
                RaiseHostStateObserved(stateSnapshot);
            }

            return feedback;
        }

        public async Task<FileDoSessionInterruptResult> InterruptAsync(CancellationToken cancellationToken = default)
        {
            string sessionId;
            lock (_stateLock)
            {
                sessionId = _hostSessionId;
            }

            FileDoSessionInterruptResult res = await _client.InterruptAsync(sessionId, cancellationToken)
                .ConfigureAwait(false);

            FileDoHostStateSnapshot? stateSnapshot = null;
            lock (_stateLock)
            {
                if (!string.IsNullOrWhiteSpace(res.State))
                {
                    _hostState = res.State;
                    stateSnapshot = new FileDoHostStateSnapshot(_hostSessionId, _hostState, _exitCode, _stopReason, _logPath, DateTimeOffset.UtcNow);
                }
            }

            if (stateSnapshot != null)
            {
                RaiseHostStateObserved(stateSnapshot);
            }

            return res;
        }

        public async Task<ExternalHostMessageDeliveryResult> SendExternalMessageAsync(
            string text,
            string? sender = null,
            CancellationToken cancellationToken = default)
        {
            FileDoMessageDeliveryFeedback feedback = await SendMessageAsync(text, sender, cancellationToken)
                .ConfigureAwait(false);
            return new ExternalHostMessageDeliveryResult(
                feedback.Ok,
                feedback.DeliveryMode,
                feedback.SessionState,
                feedback.Reason,
                feedback.Error);
        }

        public async Task<ExternalHostInterruptResult> InterruptExternalAsync(
            CancellationToken cancellationToken = default)
        {
            FileDoSessionInterruptResult res = await InterruptAsync(cancellationToken)
                .ConfigureAwait(false);
            return new ExternalHostInterruptResult(
                res.Ok,
                res.Supported,
                res.State,
                res.Reason,
                res.Error);
        }

        public void ApplyExternalRecord(FileDoSessionRecord record)
        {
            if (record == null)
            {
                return;
            }

            FileDoHostStateSnapshot? stateSnapshot = null;
            lock (_stateLock)
            {
                if (_disposed)
                {
                    return;
                }

                string previousState = _hostState;
                int? previousExitCode = _exitCode;
                string previousReason = _stopReason;
                ApplySessionRecordLocked(record);

                bool changed = !string.Equals(previousState, _hostState, StringComparison.Ordinal)
                    || previousExitCode != _exitCode
                    || !string.Equals(previousReason, _stopReason, StringComparison.Ordinal);
                if (changed && !string.IsNullOrWhiteSpace(_hostState))
                {
                    stateSnapshot = new FileDoHostStateSnapshot(
                        _hostSessionId,
                        _hostState,
                        _exitCode,
                        _stopReason,
                        _logPath,
                        DateTimeOffset.UtcNow);
                }
            }

            if (stateSnapshot != null)
            {
                RaiseHostStateObserved(stateSnapshot);
            }
        }

        public async Task<FileDoSessionStopResult> StopSessionAsync(
            string? grace = null,
            CancellationToken cancellationToken = default)
        {
            string sessionId;
            lock (_stateLock)
            {
                sessionId = _hostSessionId;
            }

            string effectiveGrace = string.IsNullOrWhiteSpace(grace)
                ? FormatGraceSeconds(_options.DefaultStopGrace)
                : grace.Trim();

            FileDoSessionStopResult res = await _client.StopSessionAsync(sessionId, effectiveGrace, cancellationToken)
                .ConfigureAwait(false);

            if (res.Ok)
            {
                CancelPoller();
                int exitCode = res.Session?.ExitCode ?? 0;
                string state = !string.IsNullOrWhiteSpace(res.Session?.State) ? res.Session!.State : "ended";
                string stopReason = !string.IsNullOrWhiteSpace(res.Session?.StopReason) ? res.Session!.StopReason : "stopped";
                CompleteExit(exitCode, state, stopReason, res.Session?.LogPath);
            }

            return res;
        }

        public async Task<int> PollOutputOnceAsync(CancellationToken cancellationToken = default)
        {
            string sessionId;
            long offset;
            int maxBytes;
            lock (_stateLock)
            {
                if (_disposed || !_started || string.IsNullOrWhiteSpace(_hostSessionId))
                {
                    return 0;
                }
                sessionId = _hostSessionId;
                offset = _outputOffset;
                maxBytes = _options.OutputReadMaxBytes > 0 ? _options.OutputReadMaxBytes : 65536;
            }

            bool gateEntered = false;
            try
            {
                await _pollGate.WaitAsync(cancellationToken).ConfigureAwait(false);
                gateEntered = true;
            }
            catch (ObjectDisposedException)
            {
                return 0;
            }

            try
            {
                lock (_stateLock)
                {
                    if (_disposed || !_started)
                    {
                        return 0;
                    }
                    offset = _outputOffset;
                }

                FileDoSessionOutputResult res = await _client.ReadOutputAsync(sessionId, offset, maxBytes, null, cancellationToken)
                    .ConfigureAwait(false);
                if (!res.Ok)
                {
                    return 0;
                }

                byte[] bytes = string.IsNullOrEmpty(res.Text) ? Array.Empty<byte>() : Utf8NoBom.GetBytes(res.Text);
                bool emitBytes = false;
                FileDoHostStateSnapshot? stateSnapshot = null;
                bool shouldFinalizeExit;
                string observedState;

                lock (_stateLock)
                {
                    if (_disposed)
                    {
                        return 0;
                    }

                    long nextOffset = res.NextOffset > _outputOffset
                        ? res.NextOffset
                        : _outputOffset + bytes.Length;
                    if (bytes.Length > 0)
                    {
                        emitBytes = true;
                    }
                    _outputOffset = nextOffset;

                    if (!string.IsNullOrWhiteSpace(res.LogPath))
                    {
                        _logPath = res.LogPath;
                    }
                    if (!string.IsNullOrWhiteSpace(res.State))
                    {
                        _hostState = res.State;
                        stateSnapshot = new FileDoHostStateSnapshot(_hostSessionId, _hostState, _exitCode, _stopReason, _logPath, DateTimeOffset.UtcNow);
                    }

                    observedState = _hostState;
                    bool isTerminal = res.Done || IsTerminalState(observedState);
                    shouldFinalizeExit = isTerminal && (res.Eof || bytes.Length == 0);
                }

                if (emitBytes)
                {
                    RaiseOutputReceived(bytes);
                }

                if (stateSnapshot != null)
                {
                    RaiseHostStateObserved(stateSnapshot);
                }

                if (shouldFinalizeExit && !_exitTcs.Task.IsCompleted)
                {
                    int exitCode = 0;
                    string stopReason = string.Empty;
                    string? logPath = null;
                    string finalState = observedState;

                    try
                    {
                        FileDoSessionStatusResult statusRes = await _client.GetStatusAsync(sessionId, cancellationToken)
                            .ConfigureAwait(false);
                        if (statusRes.Ok && statusRes.Session != null)
                        {
                            exitCode = statusRes.Session.ExitCode ?? (string.Equals(statusRes.Session.State, "failed", StringComparison.OrdinalIgnoreCase) ? 1 : 0);
                            stopReason = statusRes.Session.StopReason;
                            if (!string.IsNullOrWhiteSpace(statusRes.Session.LogPath))
                            {
                                logPath = statusRes.Session.LogPath;
                            }
                            if (!string.IsNullOrWhiteSpace(statusRes.Session.State))
                            {
                                finalState = statusRes.Session.State;
                            }
                        }
                        else if (string.Equals(finalState, "failed", StringComparison.OrdinalIgnoreCase))
                        {
                            exitCode = 1;
                        }
                    }
                    catch
                    {
                        if (string.Equals(finalState, "failed", StringComparison.OrdinalIgnoreCase))
                        {
                            exitCode = 1;
                        }
                    }

                    CompleteExit(exitCode, finalState, stopReason, logPath);
                }

                return bytes.Length;
            }
            finally
            {
                if (gateEntered)
                {
                    try
                    {
                        _pollGate.Release();
                    }
                    catch (ObjectDisposedException)
                    {
                        // Disposed concurrently while polling.
                    }
                }
            }
        }

        /// <summary>
        /// Detaches from the FileDO host session by stopping local polling only.
        /// Never calls <c>session stop</c> or <c>session interrupt</c>.
        /// </summary>
        public void Dispose()
        {
            CancellationTokenSource? pollCts;
            lock (_stateLock)
            {
                if (_disposed)
                {
                    return;
                }

                _disposed = true;
                pollCts = _pollCts;
                _pollCts = null;
            }

            if (pollCts != null)
            {
                try
                {
                    pollCts.Cancel();
                }
                catch
                {
                    // Ignore cancellation faults during detach.
                }
                pollCts.Dispose();
            }

            // Intentionally do not dispose _pollGate synchronously while a background poll may exit;
            // the detached loop terminates promptly once pollCts is canceled.
        }

        private async Task BackgroundPollLoopAsync(CancellationToken cancellationToken)
        {
            TimeSpan interval = _options.PollInterval > TimeSpan.Zero
                ? _options.PollInterval
                : TimeSpan.FromMilliseconds(250);

            while (!cancellationToken.IsCancellationRequested)
            {
                try
                {
                    int bytesRead = await PollOutputOnceAsync(cancellationToken).ConfigureAwait(false);
                    if (_exitTcs.Task.IsCompleted)
                    {
                        return;
                    }
                    if (bytesRead == 0)
                    {
                        await Task.Delay(interval, cancellationToken).ConfigureAwait(false);
                    }
                }
                catch (OperationCanceledException)
                {
                    return;
                }
                catch
                {
                    try
                    {
                        await Task.Delay(interval, cancellationToken).ConfigureAwait(false);
                    }
                    catch (OperationCanceledException)
                    {
                        return;
                    }
                }
            }
        }

        private FileDoSessionStartRequest BuildStartRequest(ConPtyStartOptions options)
        {
            FileDoSessionStartRequest src = _options.StartRequest
                ?? throw new InvalidOperationException("Either ExistingSession/ExistingSessionId or StartRequest must be provided.");

            return new FileDoSessionStartRequest
            {
                Profile = src.Profile,
                WorkingDirectory = !string.IsNullOrWhiteSpace(src.WorkingDirectory) ? src.WorkingDirectory : options.WorkingDirectory,
                Prompt = src.Prompt,
                Title = src.Title,
                Model = src.Model,
                EnvironmentVariables = src.EnvironmentVariables ?? options.EnvironmentVariables,
                Slots = src.Slots,
                Wait = src.Wait,
                Sender = !string.IsNullOrWhiteSpace(src.Sender) ? src.Sender : _options.DefaultSender,
                AdditionalSecrets = src.AdditionalSecrets
            };
        }

        private void ApplySessionRecordLocked(FileDoSessionRecord record)
        {
            if (!string.IsNullOrWhiteSpace(record.Id))
            {
                _hostSessionId = record.Id;
            }
            if (!string.IsNullOrWhiteSpace(record.Profile))
            {
                _profile = record.Profile;
            }
            if (!string.IsNullOrWhiteSpace(record.Model))
            {
                _model = record.Model;
            }
            if (!string.IsNullOrWhiteSpace(record.LogPath))
            {
                _logPath = record.LogPath;
            }
            if (!string.IsNullOrWhiteSpace(record.StartedBy))
            {
                _startedBy = record.StartedBy;
            }
            if (!string.IsNullOrWhiteSpace(record.State))
            {
                _hostState = record.State;
            }
            if (!string.IsNullOrWhiteSpace(record.StopReason))
            {
                _stopReason = record.StopReason;
            }
            if (record.ProcessId.HasValue && record.ProcessId.Value > 0)
            {
                _processId = record.ProcessId.Value;
            }
            if (record.ExitCode.HasValue)
            {
                _exitCode = record.ExitCode;
            }
        }

        private void CancelPoller()
        {
            CancellationTokenSource? pollCts;
            lock (_stateLock)
            {
                pollCts = _pollCts;
                _pollCts = null;
            }

            if (pollCts != null)
            {
                try
                {
                    pollCts.Cancel();
                }
                catch
                {
                    // Ignore cancellation faults.
                }
                pollCts.Dispose();
            }
        }

        private void CompleteExit(int exitCode, string state, string stopReason, string? logPath)
        {
            FileDoHostStateSnapshot snapshot;
            lock (_stateLock)
            {
                if (!_exitCode.HasValue)
                {
                    _exitCode = exitCode;
                }
                if (!string.IsNullOrWhiteSpace(state))
                {
                    _hostState = state;
                }
                if (!string.IsNullOrWhiteSpace(stopReason))
                {
                    _stopReason = stopReason;
                }
                if (!string.IsNullOrWhiteSpace(logPath))
                {
                    _logPath = logPath;
                }
                snapshot = new FileDoHostStateSnapshot(_hostSessionId, _hostState, _exitCode, _stopReason, _logPath, DateTimeOffset.UtcNow);
            }

            RaiseHostStateObserved(snapshot);
            _exitTcs.TrySetResult(exitCode);
            if (Interlocked.Exchange(ref _exitEventRaised, 1) == 0)
            {
                try
                {
                    Exited?.Invoke(this, exitCode);
                }
                catch
                {
                    // Fault-isolate subscribers.
                }
            }
        }

        private void RaiseOutputReceived(byte[] bytes)
        {
            try
            {
                OutputReceived?.Invoke(this, bytes);
            }
            catch
            {
                // Fault-isolate subscribers.
            }
        }

        private void RaiseMessageDelivered(FileDoMessageDeliveryFeedback feedback)
        {
            try
            {
                MessageDelivered?.Invoke(this, feedback);
            }
            catch
            {
                // Fault-isolate subscribers.
            }
        }

        private void RaiseHostStateObserved(FileDoHostStateSnapshot snapshot)
        {
            try
            {
                HostStateObserved?.Invoke(this, snapshot);
            }
            catch
            {
                // Fault-isolate subscribers.
            }
        }

        private static bool IsTerminalState(string state)
        {
            return string.Equals(state, "ended", StringComparison.OrdinalIgnoreCase)
                || string.Equals(state, "failed", StringComparison.OrdinalIgnoreCase)
                || string.Equals(state, "stopped", StringComparison.OrdinalIgnoreCase)
                || string.Equals(state, "terminated", StringComparison.OrdinalIgnoreCase);
        }

        private static string FormatGraceSeconds(TimeSpan grace)
        {
            int seconds = Math.Max(1, (int)Math.Ceiling(grace.TotalSeconds));
            return seconds.ToString(CultureInfo.InvariantCulture) + "s";
        }

        private void ThrowIfDisposed()
        {
            if (_disposed)
            {
                throw new ObjectDisposedException(nameof(FileDoSessionHost));
            }
        }
    }
}
