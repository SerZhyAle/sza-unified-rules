#nullable enable
using System;
using System.Collections.Generic;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace PQShell.Modern.Terminal
{
    /// <summary>
    /// Grouping category for hosted terminal sessions.
    /// </summary>
    public enum TerminalSessionType
    {
        Agent = 0,
        Worker = 1,
        Build = 2,
        Shell = 3
    }

    /// <summary>
    /// Lifecycle state of a hosted terminal session.
    /// </summary>
    public enum TerminalSessionState
    {
        Created = 0,
        Starting = 1,
        Running = 2,
        Stopping = 3,
        Exited = 4,
        Failed = 5,
        Terminated = 6
    }

    /// <summary>
    /// Immutable grouping and launch metadata for a terminal session.
    /// </summary>
    public sealed class TerminalSessionMetadata
    {
        public TerminalSessionMetadata(
            string sessionId,
            string projectKey,
            TerminalSessionType sessionType,
            string title,
            string workingDirectory,
            string command,
            DateTimeOffset createdAtUtc)
            : this(
                sessionId,
                projectKey,
                sessionType,
                title,
                workingDirectory,
                command,
                createdAtUtc,
                isHostBacked: false,
                hostSessionId: string.Empty,
                profile: string.Empty,
                model: string.Empty,
                logPath: string.Empty,
                startedBy: string.Empty)
        {
        }

        public TerminalSessionMetadata(
            string sessionId,
            string projectKey,
            TerminalSessionType sessionType,
            string title,
            string workingDirectory,
            string command,
            DateTimeOffset createdAtUtc,
            bool isHostBacked,
            string? hostSessionId,
            string? profile,
            string? model,
            string? logPath,
            string? startedBy)
        {
            SessionId = sessionId;
            ProjectKey = projectKey;
            SessionType = sessionType;
            Title = title;
            WorkingDirectory = workingDirectory;
            Command = command;
            CreatedAtUtc = createdAtUtc;
            IsHostBacked = isHostBacked;
            HostSessionId = hostSessionId ?? string.Empty;
            Profile = profile ?? string.Empty;
            Model = model ?? string.Empty;
            LogPath = logPath ?? string.Empty;
            StartedBy = startedBy ?? string.Empty;
        }

        public string SessionId { get; }
        public string ProjectKey { get; }
        public TerminalSessionType SessionType { get; }
        public string Title { get; }
        public string WorkingDirectory { get; }
        public string Command { get; }
        public DateTimeOffset CreatedAtUtc { get; }
        public bool IsHostBacked { get; }
        public string HostSessionId { get; }
        public string Profile { get; }
        public string Model { get; }
        public string LogPath { get; }
        public string StartedBy { get; }

        public TerminalSessionMetadata WithTitle(string title)
        {
            if (string.IsNullOrWhiteSpace(title))
            {
                throw new ArgumentException("Session title must not be empty.", nameof(title));
            }

            return new TerminalSessionMetadata(
                SessionId,
                ProjectKey,
                SessionType,
                title,
                WorkingDirectory,
                Command,
                CreatedAtUtc,
                IsHostBacked,
                HostSessionId,
                Profile,
                Model,
                LogPath,
                StartedBy);
        }

        public TerminalSessionMetadata WithHostMetadata(
            bool? isHostBacked = null,
            string? hostSessionId = null,
            string? profile = null,
            string? model = null,
            string? logPath = null,
            string? startedBy = null)
        {
            return new TerminalSessionMetadata(
                SessionId,
                ProjectKey,
                SessionType,
                Title,
                WorkingDirectory,
                Command,
                CreatedAtUtc,
                isHostBacked ?? IsHostBacked,
                hostSessionId ?? HostSessionId,
                profile ?? Profile,
                model ?? Model,
                logPath ?? LogPath,
                startedBy ?? StartedBy);
        }
    }

    /// <summary>
    /// Request parameters for creating and optionally starting a <see cref="TerminalSession"/>.
    /// </summary>
    public sealed class TerminalSessionStartRequest
    {
        public const int DefaultReplayBufferBytes = 256 * 1024;

        public string? SessionId { get; set; }
        public string ProjectKey { get; set; } = string.Empty;
        public TerminalSessionType SessionType { get; set; } = TerminalSessionType.Shell;
        public string Title { get; set; } = string.Empty;
        public string WorkingDirectory { get; set; } = string.Empty;
        public string Command { get; set; } = string.Empty;
        public int Columns { get; set; } = 120;
        public int Rows { get; set; } = 30;
        public IReadOnlyDictionary<string, string>? EnvironmentVariables { get; set; }
        public bool EnableUtf8Environment { get; set; } = true;
        public int MirrorReplayBufferBytes { get; set; } = DefaultReplayBufferBytes;
        public Func<IConPtyHost>? HostFactory { get; set; }
        public bool IsHostBacked { get; set; }
        public string HostSessionId { get; set; } = string.Empty;
        public string Profile { get; set; } = string.Empty;
        public string Model { get; set; } = string.Empty;
        public string LogPath { get; set; } = string.Empty;
        public string StartedBy { get; set; } = string.Empty;
        public string? Prompt { get; set; }
    }

    /// <summary>
    /// Sequenced output chunk emitted to in-process consumers and mirror subscribers.
    /// </summary>
    public sealed class TerminalMirrorChunk
    {
        private readonly byte[] _rawUtf8Bytes;

        public TerminalMirrorChunk(
            string sessionId,
            long sequence,
            DateTimeOffset timestampUtc,
            byte[] rawUtf8Bytes,
            string text)
        {
            SessionId = sessionId;
            Sequence = sequence;
            TimestampUtc = timestampUtc;
            _rawUtf8Bytes = rawUtf8Bytes == null ? Array.Empty<byte>() : (byte[])rawUtf8Bytes.Clone();
            Text = text ?? string.Empty;
        }

        public string SessionId { get; }
        public long Sequence { get; }
        public DateTimeOffset TimestampUtc { get; }
        public byte[] RawUtf8Bytes => (byte[])_rawUtf8Bytes.Clone();
        public string Text { get; }
    }

    public sealed class TerminalMirrorResizeEvent
    {
        public TerminalMirrorResizeEvent(
            string sessionId,
            long sequence,
            DateTimeOffset timestampUtc,
            int columns,
            int rows)
        {
            SessionId = sessionId;
            Sequence = sequence;
            TimestampUtc = timestampUtc;
            Columns = columns;
            Rows = rows;
        }

        public string SessionId { get; }
        public long Sequence { get; }
        public DateTimeOffset TimestampUtc { get; }
        public int Columns { get; }
        public int Rows { get; }
    }

    public sealed class TerminalMirrorInputEvent
    {
        public TerminalMirrorInputEvent(
            string sessionId,
            long sequence,
            DateTimeOffset timestampUtc,
            int byteCount,
            string source,
            bool isControlSignal)
        {
            SessionId = sessionId;
            Sequence = sequence;
            TimestampUtc = timestampUtc;
            ByteCount = byteCount;
            Source = source;
            IsControlSignal = isControlSignal;
        }

        public string SessionId { get; }
        public long Sequence { get; }
        public DateTimeOffset TimestampUtc { get; }
        public int ByteCount { get; }
        public string Source { get; }
        public bool IsControlSignal { get; }
    }

    public sealed class TerminalMirrorStateEvent
    {
        public TerminalMirrorStateEvent(
            string sessionId,
            long sequence,
            DateTimeOffset timestampUtc,
            TerminalSessionState previousState,
            TerminalSessionState currentState,
            int? exitCode,
            string? reason)
        {
            SessionId = sessionId;
            Sequence = sequence;
            TimestampUtc = timestampUtc;
            PreviousState = previousState;
            CurrentState = currentState;
            ExitCode = exitCode;
            Reason = reason;
        }

        public string SessionId { get; }
        public long Sequence { get; }
        public DateTimeOffset TimestampUtc { get; }
        public TerminalSessionState PreviousState { get; }
        public TerminalSessionState CurrentState { get; }
        public int? ExitCode { get; }
        public string? Reason { get; }
    }

    /// <summary>
    /// Point-in-time snapshot delivered to new mirror subscribers before sequenced deltas.
    /// </summary>
    public sealed class TerminalSessionSnapshot
    {
        public TerminalSessionSnapshot(
            TerminalSessionMetadata metadata,
            TerminalSessionState state,
            int columns,
            int rows,
            int processId,
            int? exitCode,
            bool isDetached,
            int attachedUiCount,
            long latestSequence,
            DateTimeOffset snapshotAtUtc,
            IReadOnlyList<TerminalMirrorChunk> recentChunks)
        {
            Metadata = metadata;
            State = state;
            Columns = columns;
            Rows = rows;
            ProcessId = processId;
            ExitCode = exitCode;
            IsDetached = isDetached;
            AttachedUiCount = attachedUiCount;
            LatestSequence = latestSequence;
            SnapshotAtUtc = snapshotAtUtc;
            RecentChunks = recentChunks;
        }

        public TerminalSessionMetadata Metadata { get; }
        public TerminalSessionState State { get; }
        public int Columns { get; }
        public int Rows { get; }
        public int ProcessId { get; }
        public int? ExitCode { get; }
        public bool IsDetached { get; }
        public int AttachedUiCount { get; }
        public long LatestSequence { get; }
        public DateTimeOffset SnapshotAtUtc { get; }
        public IReadOnlyList<TerminalMirrorChunk> RecentChunks { get; }
    }

    /// <summary>
    /// Thread-safe, in-process subscriber seam for future remote mirroring (CANONR-0943/CANONR-0946).
    /// Opens zero listening network ports.
    /// </summary>
    public interface ITerminalSessionMirror
    {
        void OnSnapshot(TerminalSessionSnapshot snapshot);
        void OnOutputChunk(TerminalMirrorChunk chunk);
        void OnResized(TerminalMirrorResizeEvent resizeEvent);
        void OnInput(TerminalMirrorInputEvent inputEvent);
        void OnStateChanged(TerminalMirrorStateEvent stateEvent);
    }

    /// <summary>
    /// Minimal host-backing metadata and detach contract implemented by external session hosts
    /// (such as <c>FileDoSessionHost</c>) so <see cref="TerminalSession"/> detaches on dispose
    /// without coupling to a concrete host implementation.
    /// </summary>
    public interface IExternalTerminalHost : IConPtyHost
    {
        bool IsHostBacked { get; }
        bool DetachOnDispose { get; }
        string HostSessionId { get; }
        string Profile { get; }
        string Model { get; }
        string LogPath { get; }
        string StartedBy { get; }
    }

    /// <summary>
    /// Pure-.NET delivery feedback returned by <see cref="IExternalControllableTerminalHost.SendExternalMessageAsync"/>.
    /// </summary>
    public sealed class ExternalHostMessageDeliveryResult
    {
        public ExternalHostMessageDeliveryResult(
            bool ok,
            string? deliveryMode,
            string? sessionState,
            string? reason,
            string? error)
        {
            Ok = ok;
            DeliveryMode = deliveryMode ?? string.Empty;
            SessionState = sessionState ?? string.Empty;
            Reason = reason ?? string.Empty;
            Error = error ?? string.Empty;
        }

        public bool Ok { get; }
        public string DeliveryMode { get; }
        public string SessionState { get; }
        public string Reason { get; }
        public string Error { get; }
    }

    /// <summary>
    /// Pure-.NET interrupt outcome returned by <see cref="IExternalControllableTerminalHost.InterruptExternalAsync"/>.
    /// </summary>
    public sealed class ExternalHostInterruptResult
    {
        public ExternalHostInterruptResult(
            bool ok,
            bool supported,
            string? sessionState,
            string? reason,
            string? error)
        {
            Ok = ok;
            Supported = supported;
            SessionState = sessionState ?? string.Empty;
            Reason = reason ?? string.Empty;
            Error = error ?? string.Empty;
        }

        public bool Ok { get; }
        public bool Supported { get; }
        public string SessionState { get; }
        public string Reason { get; }
        public string Error { get; }
    }

    /// <summary>
    /// Optional async message and turn-interrupt contract implemented by external session hosts
    /// so RemoteBridge and UI controllers stay decoupled from concrete host classes.
    /// </summary>
    public interface IExternalControllableTerminalHost : IExternalTerminalHost
    {
        Task<ExternalHostMessageDeliveryResult> SendExternalMessageAsync(
            string text,
            string? sender = null,
            CancellationToken cancellationToken = default);

        Task<ExternalHostInterruptResult> InterruptExternalAsync(
            CancellationToken cancellationToken = default);
    }

    /// <summary>
    /// Decoupled, UI-independent terminal session backed by an <see cref="IConPtyHost"/>.
    /// Survives tab closes, floating window closes, and screen locks until explicitly stopped.
    /// </summary>
    public sealed class TerminalSession : IDisposable
    {
        public const int MaxReplayChunks = 4096;
        private static readonly UTF8Encoding Utf8NoBom = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);

        private readonly object _syncRoot = new object();
        private readonly object _dispatchQueueLock = new object();
        private readonly Func<IConPtyHost> _hostFactory;
        private readonly TerminalSessionStartRequest _request;
        private readonly Decoder _utf8Decoder = Encoding.UTF8.GetDecoder();
        private readonly HashSet<string> _attachedUiViews = new HashSet<string>(StringComparer.Ordinal);
        private readonly Queue<TerminalMirrorChunk> _replayChunks = new Queue<TerminalMirrorChunk>();
        private readonly List<MirrorSubscription> _mirrors = new List<MirrorSubscription>();
        private readonly Queue<Action> _dispatchQueue = new Queue<Action>();
        private readonly int _maxReplayBytes;

        private TerminalSessionMetadata _metadata;
        private TerminalSessionState _state = TerminalSessionState.Created;
        private IConPtyHost? _host;
        private int _columns;
        private int _rows;
        private int _processId;
        private int? _exitCode;
        private int _replayBytes;
        private long _sequence;
        private bool _isDrainingDispatch;
        private bool _disposed;

        public TerminalSession(
            TerminalSessionStartRequest request,
            Func<IConPtyHost>? hostFactory = null)
        {
            if (request == null)
            {
                throw new ArgumentNullException(nameof(request));
            }

            if (string.IsNullOrWhiteSpace(request.Command) && !request.IsHostBacked)
            {
                throw new ArgumentException("Session command must not be empty.", nameof(request));
            }

            ConPtyNative.ValidateDimensions(request.Columns, request.Rows);

            _request = request;
            _hostFactory = request.HostFactory ?? hostFactory ?? (static () => new ConPtyProcess());
            _maxReplayBytes = request.MirrorReplayBufferBytes > 0
                ? request.MirrorReplayBufferBytes
                : TerminalSessionStartRequest.DefaultReplayBufferBytes;

            string commandLabel = string.IsNullOrWhiteSpace(request.Command)
                ? (!string.IsNullOrWhiteSpace(request.Profile) ? $"filedo session ({request.Profile.Trim()})" : "filedo session")
                : request.Command;

            string sessionId = string.IsNullOrWhiteSpace(request.SessionId)
                ? Guid.NewGuid().ToString("N")
                : request.SessionId.Trim();
            string projectKey = string.IsNullOrWhiteSpace(request.ProjectKey)
                ? "default"
                : request.ProjectKey.Trim();
            string title = string.IsNullOrWhiteSpace(request.Title)
                ? $"{request.SessionType}: {projectKey}"
                : request.Title.Trim();

            _metadata = new TerminalSessionMetadata(
                sessionId,
                projectKey,
                request.SessionType,
                title,
                request.WorkingDirectory ?? string.Empty,
                commandLabel,
                DateTimeOffset.UtcNow,
                request.IsHostBacked,
                request.HostSessionId,
                request.Profile,
                request.Model,
                request.LogPath,
                request.StartedBy);
            _columns = request.Columns;
            _rows = request.Rows;
        }

        public string SessionId => _metadata.SessionId;

        public bool IsHostBacked
        {
            get { lock (_syncRoot) { return _metadata.IsHostBacked; } }
        }

        public IExternalTerminalHost? ManagedHost
        {
            get { lock (_syncRoot) { return _host as IExternalTerminalHost; } }
        }

        public TerminalSessionMetadata Metadata
        {
            get { lock (_syncRoot) { return _metadata; } }
        }

        public TerminalSessionState State
        {
            get { lock (_syncRoot) { return _state; } }
        }

        public int Columns
        {
            get { lock (_syncRoot) { return _columns; } }
        }

        public int Rows
        {
            get { lock (_syncRoot) { return _rows; } }
        }

        public int ProcessId
        {
            get { lock (_syncRoot) { return _processId; } }
        }

        public int? ExitCode
        {
            get { lock (_syncRoot) { return _exitCode; } }
        }

        public int AttachedUiCount
        {
            get { lock (_syncRoot) { return _attachedUiViews.Count; } }
        }

        public bool IsAlive
        {
            get
            {
                lock (_syncRoot)
                {
                    return _state == TerminalSessionState.Starting
                        || _state == TerminalSessionState.Running
                        || _state == TerminalSessionState.Stopping;
                }
            }
        }

        public bool IsDetached
        {
            get
            {
                lock (_syncRoot)
                {
                    bool alive = _state == TerminalSessionState.Starting
                        || _state == TerminalSessionState.Running
                        || _state == TerminalSessionState.Stopping;
                    return alive && _attachedUiViews.Count == 0;
                }
            }
        }

        public long LatestSequence
        {
            get { lock (_syncRoot) { return _sequence; } }
        }

        public event EventHandler<TerminalMirrorChunk>? OutputChunkReceived;
        public event EventHandler<TerminalMirrorStateEvent>? StateChanged;
        public event EventHandler<TerminalMirrorResizeEvent>? Resized;
        public event EventHandler<TerminalSessionMetadata>? MetadataChanged;
        public event EventHandler<int>? UiAttachmentChanged;

        public void Start()
        {
            IConPtyHost host;
            TerminalMirrorStateEvent startingEvent;
            List<MirrorSubscription> startingMirrors;

            lock (_syncRoot)
            {
                ThrowIfDisposed();
                if (_state != TerminalSessionState.Created)
                {
                    throw new InvalidOperationException($"Session '{SessionId}' cannot start from state {_state}.");
                }

                host = _hostFactory();
                _host = host;
                startingEvent = TransitionStateLocked(TerminalSessionState.Starting, exitCode: null, reason: "starting");
                startingMirrors = SnapshotMirrorsLocked();
            }

            EnqueueDispatch(() => DispatchStateEvent(startingMirrors, startingEvent));

            host.OutputReceived += OnHostOutputReceived;
            host.Exited += OnHostExited;

            try
            {
                var startOptions = new ConPtyStartOptions
                {
                    CommandLine = _metadata.Command,
                    WorkingDirectory = string.IsNullOrWhiteSpace(_metadata.WorkingDirectory)
                        ? null
                        : _metadata.WorkingDirectory,
                    Columns = _columns,
                    Rows = _rows,
                    EnvironmentVariables = _request.EnvironmentVariables,
                    EnableUtf8Environment = _request.EnableUtf8Environment
                };

                host.Start(startOptions);

                TerminalMirrorStateEvent? runningEvent = null;
                List<MirrorSubscription>? runningMirrors = null;
                lock (_syncRoot)
                {
                    _processId = host.ProcessId;
                    if (host is IExternalTerminalHost managed)
                    {
                        _metadata = _metadata.WithHostMetadata(
                            isHostBacked: true,
                            hostSessionId: !string.IsNullOrWhiteSpace(managed.HostSessionId) ? managed.HostSessionId : _metadata.HostSessionId,
                            profile: !string.IsNullOrWhiteSpace(managed.Profile) ? managed.Profile : _metadata.Profile,
                            model: !string.IsNullOrWhiteSpace(managed.Model) ? managed.Model : _metadata.Model,
                            logPath: !string.IsNullOrWhiteSpace(managed.LogPath) ? managed.LogPath : _metadata.LogPath,
                            startedBy: !string.IsNullOrWhiteSpace(managed.StartedBy) ? managed.StartedBy : _metadata.StartedBy);
                    }
                    if (_state == TerminalSessionState.Starting)
                    {
                        runningEvent = TransitionStateLocked(TerminalSessionState.Running, exitCode: null, reason: "started");
                        runningMirrors = SnapshotMirrorsLocked();
                    }
                }

                if (runningEvent != null && runningMirrors != null)
                {
                    EnqueueDispatch(() => DispatchStateEvent(runningMirrors, runningEvent));
                }
            }
            catch (Exception ex)
            {
                host.OutputReceived -= OnHostOutputReceived;
                host.Exited -= OnHostExited;
                SafeDispose(host);

                TerminalMirrorStateEvent failedEvent;
                List<MirrorSubscription> failedMirrors;
                lock (_syncRoot)
                {
                    _host = null;
                    failedEvent = TransitionStateLocked(TerminalSessionState.Failed, exitCode: null, reason: ex.Message);
                    failedMirrors = SnapshotMirrorsLocked();
                }

                EnqueueDispatch(() => DispatchStateEvent(failedMirrors, failedEvent));
                throw;
            }
        }

        public void WriteInput(string text, string source = "local")
        {
            if (text == null)
            {
                throw new ArgumentNullException(nameof(text));
            }

            if (text.Length == 0)
            {
                return;
            }

            WriteInput(Utf8NoBom.GetBytes(text), source);
        }

        public void WriteInput(byte[] utf8Bytes, string source = "local")
        {
            if (utf8Bytes == null)
            {
                throw new ArgumentNullException(nameof(utf8Bytes));
            }

            if (utf8Bytes.Length == 0)
            {
                return;
            }

            IConPtyHost? host;
            TerminalMirrorInputEvent inputEvent;
            List<MirrorSubscription> mirrors;

            lock (_syncRoot)
            {
                if (_disposed || _host == null || !IsAliveCoreLocked())
                {
                    return;
                }

                host = _host;
                long seq = ++_sequence;
                inputEvent = new TerminalMirrorInputEvent(
                    SessionId,
                    seq,
                    DateTimeOffset.UtcNow,
                    utf8Bytes.Length,
                    string.IsNullOrWhiteSpace(source) ? "local" : source,
                    isControlSignal: false);
                mirrors = SnapshotMirrorsLocked();
            }

            host.WriteInput((byte[])utf8Bytes.Clone());
            EnqueueDispatch(() => DispatchInputEvent(mirrors, inputEvent));
        }

        public void SendCtrlC(string source = "ctrl-c")
        {
            IConPtyHost? host;
            TerminalMirrorInputEvent inputEvent;
            List<MirrorSubscription> mirrors;

            lock (_syncRoot)
            {
                if (_disposed || _host == null || !IsAliveCoreLocked())
                {
                    return;
                }

                host = _host;
                long seq = ++_sequence;
                inputEvent = new TerminalMirrorInputEvent(
                    SessionId,
                    seq,
                    DateTimeOffset.UtcNow,
                    byteCount: 1,
                    string.IsNullOrWhiteSpace(source) ? "ctrl-c" : source,
                    isControlSignal: true);
                mirrors = SnapshotMirrorsLocked();
            }

            host.SendCtrlC();
            EnqueueDispatch(() => DispatchInputEvent(mirrors, inputEvent));
        }

        public void Resize(int columns, int rows)
        {
            ConPtyNative.ValidateDimensions(columns, rows);

            IConPtyHost? host;
            lock (_syncRoot)
            {
                ThrowIfDisposed();
                host = _host;
                if (host == null || !IsAliveCoreLocked())
                {
                    _columns = columns;
                    _rows = rows;
                    return;
                }
            }

            host.Resize(columns, rows);

            TerminalMirrorResizeEvent resizeEvent;
            List<MirrorSubscription> mirrors;
            lock (_syncRoot)
            {
                _columns = columns;
                _rows = rows;
                long seq = ++_sequence;
                resizeEvent = new TerminalMirrorResizeEvent(
                    SessionId,
                    seq,
                    DateTimeOffset.UtcNow,
                    columns,
                    rows);
                mirrors = SnapshotMirrorsLocked();
            }

            EnqueueDispatch(() => DispatchResizeEvent(mirrors, resizeEvent));
        }

        public async Task<bool> StopGracefullyAsync(
            TimeSpan timeout,
            bool forceOnTimeout = false,
            CancellationToken cancellationToken = default)
        {
            IConPtyHost? host;
            TerminalMirrorStateEvent? stoppingEvent = null;
            List<MirrorSubscription>? stoppingMirrors = null;

            lock (_syncRoot)
            {
                if (_disposed || _host == null || !IsAliveCoreLocked())
                {
                    return true;
                }

                host = _host;
                if (_state != TerminalSessionState.Stopping)
                {
                    stoppingEvent = TransitionStateLocked(TerminalSessionState.Stopping, exitCode: null, reason: "stopping");
                    stoppingMirrors = SnapshotMirrorsLocked();
                }
            }

            if (stoppingEvent != null && stoppingMirrors != null)
            {
                EnqueueDispatch(() => DispatchStateEvent(stoppingMirrors, stoppingEvent));
            }

            bool stoppedGracefully = await host.StopGracefullyAsync(timeout, forceOnTimeout, cancellationToken)
                .ConfigureAwait(false);

            TerminalMirrorStateEvent? finalEvent = null;
            List<MirrorSubscription>? finalMirrors = null;
            lock (_syncRoot)
            {
                if (stoppedGracefully)
                {
                    if (_state == TerminalSessionState.Stopping || _state == TerminalSessionState.Running)
                    {
                        _exitCode ??= host.ExitCode ?? 0;
                        finalEvent = TransitionStateLocked(TerminalSessionState.Exited, _exitCode, reason: "stopped-gracefully");
                        finalMirrors = SnapshotMirrorsLocked();
                    }
                }
                else if (forceOnTimeout)
                {
                    if (_state == TerminalSessionState.Stopping || _state == TerminalSessionState.Running)
                    {
                        _exitCode ??= host.ExitCode ?? 1;
                        finalEvent = TransitionStateLocked(TerminalSessionState.Terminated, _exitCode, reason: "stop-timeout-terminated");
                        finalMirrors = SnapshotMirrorsLocked();
                    }
                }
                else
                {
                    if (_state == TerminalSessionState.Stopping && host.IsRunning)
                    {
                        finalEvent = TransitionStateLocked(TerminalSessionState.Running, exitCode: null, reason: "stop-timeout");
                        finalMirrors = SnapshotMirrorsLocked();
                    }
                }
            }

            if (finalEvent != null && finalMirrors != null)
            {
                EnqueueDispatch(() => DispatchStateEvent(finalMirrors, finalEvent));
            }

            return stoppedGracefully;
        }

        public void Terminate(uint exitCode = 1, string? reason = null)
        {
            IConPtyHost? host;
            TerminalMirrorStateEvent? termEvent = null;
            List<MirrorSubscription>? termMirrors = null;

            lock (_syncRoot)
            {
                if (_disposed || _state == TerminalSessionState.Terminated
                    || _state == TerminalSessionState.Exited
                    || _state == TerminalSessionState.Failed)
                {
                    return;
                }

                host = _host;
                _exitCode = unchecked((int)exitCode);
                termEvent = TransitionStateLocked(
                    TerminalSessionState.Terminated,
                    _exitCode,
                    string.IsNullOrWhiteSpace(reason) ? "terminated" : reason);
                termMirrors = SnapshotMirrorsLocked();
            }

            if (termEvent != null && termMirrors != null)
            {
                EnqueueDispatch(() => DispatchStateEvent(termMirrors, termEvent));
            }

            host?.Terminate(exitCode);
        }

        /// <summary>
        /// Sends an attributed message through an <see cref="IExternalControllableTerminalHost"/>
        /// and records a mirror input event. Returns <c>null</c> for local ConPTY sessions or
        /// when the session is not alive.
        /// </summary>
        public async Task<ExternalHostMessageDeliveryResult?> SendHostMessageAsync(
            string text,
            string? sender = null,
            CancellationToken cancellationToken = default)
        {
            if (text == null)
            {
                throw new ArgumentNullException(nameof(text));
            }

            IExternalControllableTerminalHost? controllable;
            lock (_syncRoot)
            {
                if (_disposed || !IsAliveCoreLocked() || _host is not IExternalControllableTerminalHost host)
                {
                    return null;
                }
                controllable = host;
            }

            ExternalHostMessageDeliveryResult result = await controllable
                .SendExternalMessageAsync(text, sender, cancellationToken)
                .ConfigureAwait(false);

            TerminalMirrorInputEvent inputEvent;
            List<MirrorSubscription> mirrors;
            lock (_syncRoot)
            {
                long seq = ++_sequence;
                inputEvent = new TerminalMirrorInputEvent(
                    SessionId,
                    seq,
                    DateTimeOffset.UtcNow,
                    Encoding.UTF8.GetByteCount(text),
                    string.IsNullOrWhiteSpace(sender) ? "local" : sender.Trim(),
                    isControlSignal: false);
                mirrors = SnapshotMirrorsLocked();
            }

            EnqueueDispatch(() => DispatchInputEvent(mirrors, inputEvent));
            return result;
        }

        /// <summary>
        /// Sends a turn interrupt through an <see cref="IExternalControllableTerminalHost"/>
        /// and records a mirror control-input event. Returns <c>null</c> for local ConPTY sessions
        /// or when the session is not alive.
        /// </summary>
        public async Task<ExternalHostInterruptResult?> InterruptHostAsync(
            string source = "ctrl-c",
            CancellationToken cancellationToken = default)
        {
            IExternalControllableTerminalHost? controllable;
            lock (_syncRoot)
            {
                if (_disposed || !IsAliveCoreLocked() || _host is not IExternalControllableTerminalHost host)
                {
                    return null;
                }
                controllable = host;
            }

            ExternalHostInterruptResult result = await controllable
                .InterruptExternalAsync(cancellationToken)
                .ConfigureAwait(false);

            TerminalMirrorInputEvent inputEvent;
            List<MirrorSubscription> mirrors;
            lock (_syncRoot)
            {
                long seq = ++_sequence;
                inputEvent = new TerminalMirrorInputEvent(
                    SessionId,
                    seq,
                    DateTimeOffset.UtcNow,
                    byteCount: 1,
                    string.IsNullOrWhiteSpace(source) ? "ctrl-c" : source.Trim(),
                    isControlSignal: true);
                mirrors = SnapshotMirrorsLocked();
            }

            EnqueueDispatch(() => DispatchInputEvent(mirrors, inputEvent));
            return result;
        }

        public void UpdateTitle(string newTitle)
        {
            TerminalSessionMetadata? updated = null;
            lock (_syncRoot)
            {
                TerminalSessionMetadata next = _metadata.WithTitle(newTitle);
                if (!string.Equals(next.Title, _metadata.Title, StringComparison.Ordinal))
                {
                    _metadata = next;
                    updated = next;
                }
            }

            if (updated != null)
            {
                RaiseMetadataChanged(updated);
            }
        }

        public void UpdateHostMetadata(
            string? hostSessionId = null,
            string? profile = null,
            string? model = null,
            string? logPath = null,
            string? startedBy = null)
        {
            TerminalSessionMetadata? updated = null;
            lock (_syncRoot)
            {
                TerminalSessionMetadata next = _metadata.WithHostMetadata(
                    isHostBacked: true,
                    hostSessionId: hostSessionId,
                    profile: profile,
                    model: model,
                    logPath: logPath,
                    startedBy: startedBy);
                bool changed = next.IsHostBacked != _metadata.IsHostBacked
                    || !string.Equals(next.HostSessionId, _metadata.HostSessionId, StringComparison.Ordinal)
                    || !string.Equals(next.Profile, _metadata.Profile, StringComparison.Ordinal)
                    || !string.Equals(next.Model, _metadata.Model, StringComparison.Ordinal)
                    || !string.Equals(next.LogPath, _metadata.LogPath, StringComparison.Ordinal)
                    || !string.Equals(next.StartedBy, _metadata.StartedBy, StringComparison.Ordinal);
                if (changed)
                {
                    _metadata = next;
                    updated = next;
                }
            }

            if (updated != null)
            {
                RaiseMetadataChanged(updated);
            }
        }

        private void RaiseMetadataChanged(TerminalSessionMetadata metadata)
        {
            try
            {
                MetadataChanged?.Invoke(this, metadata);
            }
            catch
            {
                // Fault-isolate metadata subscribers.
            }
        }

        /// <summary>
        /// Marks a UI tab or floating window as attached to this session.
        /// </summary>
        public void AttachUi(string viewId)
        {
            if (string.IsNullOrWhiteSpace(viewId))
            {
                throw new ArgumentException("View ID must not be empty.", nameof(viewId));
            }

            int count;
            bool changed;
            lock (_syncRoot)
            {
                changed = _attachedUiViews.Add(viewId.Trim());
                count = _attachedUiViews.Count;
            }

            if (changed)
            {
                UiAttachmentChanged?.Invoke(this, count);
            }
        }

        /// <summary>
        /// Marks a UI tab or floating window as detached without stopping or disposing the session.
        /// </summary>
        public void DetachUi(string viewId)
        {
            if (string.IsNullOrWhiteSpace(viewId))
            {
                return;
            }

            int count;
            bool changed;
            lock (_syncRoot)
            {
                changed = _attachedUiViews.Remove(viewId.Trim());
                count = _attachedUiViews.Count;
            }

            if (changed)
            {
                UiAttachmentChanged?.Invoke(this, count);
            }
        }

        public TerminalSessionSnapshot GetSnapshot()
        {
            lock (_syncRoot)
            {
                return CreateSnapshotLocked();
            }
        }

        /// <summary>
        /// Subscribes an <see cref="ITerminalSessionMirror"/> with snapshot-then-delta ordering:
        /// delivers the point-in-time snapshot first, then only events with <c>Sequence &gt; Snapshot.LatestSequence</c>.
        /// </summary>
        public IDisposable SubscribeMirror(ITerminalSessionMirror mirror)
        {
            if (mirror == null)
            {
                throw new ArgumentNullException(nameof(mirror));
            }

            var subscription = new MirrorSubscription(this, mirror);
            TerminalSessionSnapshot snapshot;

            // Lock order: subscription.DeliveryLock -> _syncRoot (never hold _syncRoot across mirror callbacks).
            lock (subscription.DeliveryLock)
            {
                lock (_syncRoot)
                {
                    ThrowIfDisposed();
                    snapshot = CreateSnapshotLocked();
                    subscription.SnapshotSequence = snapshot.LatestSequence;
                    _mirrors.Add(subscription);
                }

                try
                {
                    mirror.OnSnapshot(snapshot);
                }
                catch
                {
                    // Fault-isolate subscribers so a failing mirror never disrupts session or siblings.
                }
            }

            return subscription;
        }

        public void Dispose()
        {
            IConPtyHost? host;
            lock (_syncRoot)
            {
                if (_disposed)
                {
                    return;
                }

                _disposed = true;
                host = _host;
                _host = null;
                _attachedUiViews.Clear();
                foreach (MirrorSubscription sub in _mirrors)
                {
                    sub.Deactivate();
                }
                _mirrors.Clear();
            }

            if (host != null)
            {
                host.OutputReceived -= OnHostOutputReceived;
                host.Exited -= OnHostExited;
                bool detachOnly = host is IExternalTerminalHost managed && managed.DetachOnDispose;
                if (!detachOnly)
                {
                    try
                    {
                        host.Terminate(1);
                    }
                    catch
                    {
                        // Ignore termination errors during disposal.
                    }
                }
                SafeDispose(host);
            }
        }

        private void OnHostOutputReceived(object? sender, byte[] rawBytes)
        {
            if (rawBytes == null || rawBytes.Length == 0)
            {
                return;
            }

            TerminalMirrorChunk chunk;
            List<MirrorSubscription> mirrors;

            lock (_syncRoot)
            {
                if (_disposed)
                {
                    return;
                }

                // Call GetChars exactly once on the stateful Decoder (never pair with GetCharCount).
                var chars = new char[Encoding.UTF8.GetMaxCharCount(rawBytes.Length)];
                int charCount = _utf8Decoder.GetChars(rawBytes, 0, rawBytes.Length, chars, 0, flush: false);
                string decodedText = charCount == 0 ? string.Empty : new string(chars, 0, charCount);

                long seq = ++_sequence;
                chunk = new TerminalMirrorChunk(
                    SessionId,
                    seq,
                    DateTimeOffset.UtcNow,
                    rawBytes,
                    decodedText);

                AppendReplayChunkLocked(chunk, rawBytes.Length);
                mirrors = SnapshotMirrorsLocked();
            }

            EnqueueDispatch(() => DispatchOutputChunk(mirrors, chunk));
        }

        private void OnHostExited(object? sender, int exitCode)
        {
            TerminalMirrorStateEvent? stateEvent = null;
            List<MirrorSubscription>? mirrors = null;

            lock (_syncRoot)
            {
                if (_disposed)
                {
                    return;
                }

                _exitCode = exitCode;
                if (_state != TerminalSessionState.Terminated
                    && _state != TerminalSessionState.Exited
                    && _state != TerminalSessionState.Failed)
                {
                    stateEvent = TransitionStateLocked(TerminalSessionState.Exited, exitCode, reason: "process-exited");
                    mirrors = SnapshotMirrorsLocked();
                }
            }

            if (stateEvent != null && mirrors != null)
            {
                EnqueueDispatch(() => DispatchStateEvent(mirrors, stateEvent));
            }
        }

        private void AppendReplayChunkLocked(TerminalMirrorChunk chunk, int byteLength)
        {
            while (_replayChunks.Count > 0
                && (_replayBytes + byteLength > _maxReplayBytes || _replayChunks.Count >= MaxReplayChunks))
            {
                TerminalMirrorChunk evicted = _replayChunks.Dequeue();
                _replayBytes -= evicted.RawUtf8Bytes.Length;
            }

            if (byteLength <= _maxReplayBytes)
            {
                _replayChunks.Enqueue(chunk);
                _replayBytes += byteLength;
            }
        }

        private TerminalMirrorStateEvent TransitionStateLocked(
            TerminalSessionState nextState,
            int? exitCode,
            string? reason)
        {
            TerminalSessionState previous = _state;
            _state = nextState;
            long seq = ++_sequence;
            return new TerminalMirrorStateEvent(
                SessionId,
                seq,
                DateTimeOffset.UtcNow,
                previous,
                nextState,
                exitCode,
                reason);
        }

        private TerminalSessionSnapshot CreateSnapshotLocked()
        {
            bool alive = IsAliveCoreLocked();
            var chunksCopy = new List<TerminalMirrorChunk>(_replayChunks);
            return new TerminalSessionSnapshot(
                _metadata,
                _state,
                _columns,
                _rows,
                _processId,
                _exitCode,
                isDetached: alive && _attachedUiViews.Count == 0,
                attachedUiCount: _attachedUiViews.Count,
                latestSequence: _sequence,
                snapshotAtUtc: DateTimeOffset.UtcNow,
                recentChunks: chunksCopy);
        }

        private bool IsAliveCoreLocked()
        {
            return _state == TerminalSessionState.Starting
                || _state == TerminalSessionState.Running
                || _state == TerminalSessionState.Stopping;
        }

        private List<MirrorSubscription> SnapshotMirrorsLocked()
        {
            return _mirrors.Count == 0 ? new List<MirrorSubscription>(0) : new List<MirrorSubscription>(_mirrors);
        }

        private void RemoveMirror(MirrorSubscription subscription)
        {
            lock (_syncRoot)
            {
                _mirrors.Remove(subscription);
            }
        }

        private void EnqueueDispatch(Action action)
        {
            lock (_dispatchQueueLock)
            {
                _dispatchQueue.Enqueue(action);
                if (_isDrainingDispatch)
                {
                    return;
                }
                _isDrainingDispatch = true;
            }

            while (true)
            {
                Action next;
                lock (_dispatchQueueLock)
                {
                    if (_dispatchQueue.Count == 0)
                    {
                        _isDrainingDispatch = false;
                        return;
                    }
                    next = _dispatchQueue.Dequeue();
                }

                next();
            }
        }

        private void DispatchOutputChunk(List<MirrorSubscription> mirrors, TerminalMirrorChunk chunk)
        {
            try
            {
                OutputChunkReceived?.Invoke(this, chunk);
            }
            catch
            {
                // Fault-isolate in-process subscribers.
            }

            foreach (MirrorSubscription sub in mirrors)
            {
                sub.DeliverOutputChunk(chunk);
            }
        }

        private void DispatchResizeEvent(List<MirrorSubscription> mirrors, TerminalMirrorResizeEvent resizeEvent)
        {
            try
            {
                Resized?.Invoke(this, resizeEvent);
            }
            catch
            {
                // Fault-isolate in-process subscribers.
            }

            foreach (MirrorSubscription sub in mirrors)
            {
                sub.DeliverResized(resizeEvent);
            }
        }

        private void DispatchInputEvent(List<MirrorSubscription> mirrors, TerminalMirrorInputEvent inputEvent)
        {
            foreach (MirrorSubscription sub in mirrors)
            {
                sub.DeliverInput(inputEvent);
            }
        }

        private void DispatchStateEvent(List<MirrorSubscription> mirrors, TerminalMirrorStateEvent stateEvent)
        {
            try
            {
                StateChanged?.Invoke(this, stateEvent);
            }
            catch
            {
                // Fault-isolate in-process subscribers.
            }

            foreach (MirrorSubscription sub in mirrors)
            {
                sub.DeliverStateChanged(stateEvent);
            }
        }

        private void ThrowIfDisposed()
        {
            if (_disposed)
            {
                throw new ObjectDisposedException(nameof(TerminalSession));
            }
        }

        private static void SafeDispose(IDisposable? disposable)
        {
            try
            {
                disposable?.Dispose();
            }
            catch
            {
                // Ignore disposal faults.
            }
        }

        private sealed class MirrorSubscription : IDisposable
        {
            private readonly TerminalSession _owner;
            private readonly ITerminalSessionMirror _mirror;
            private int _active = 1;

            internal readonly object DeliveryLock = new object();
            internal long SnapshotSequence;

            public MirrorSubscription(TerminalSession owner, ITerminalSessionMirror mirror)
            {
                _owner = owner;
                _mirror = mirror;
            }

            public void Deactivate()
            {
                Interlocked.Exchange(ref _active, 0);
            }

            public void DeliverOutputChunk(TerminalMirrorChunk chunk)
            {
                if (Volatile.Read(ref _active) == 0)
                {
                    return;
                }

                lock (DeliveryLock)
                {
                    if (Volatile.Read(ref _active) == 0 || chunk.Sequence <= SnapshotSequence)
                    {
                        return;
                    }

                    try
                    {
                        _mirror.OnOutputChunk(chunk);
                    }
                    catch
                    {
                        // Fault-isolate subscriber.
                    }
                }
            }

            public void DeliverResized(TerminalMirrorResizeEvent resizeEvent)
            {
                if (Volatile.Read(ref _active) == 0)
                {
                    return;
                }

                lock (DeliveryLock)
                {
                    if (Volatile.Read(ref _active) == 0 || resizeEvent.Sequence <= SnapshotSequence)
                    {
                        return;
                    }

                    try
                    {
                        _mirror.OnResized(resizeEvent);
                    }
                    catch
                    {
                        // Fault-isolate subscriber.
                    }
                }
            }

            public void DeliverInput(TerminalMirrorInputEvent inputEvent)
            {
                if (Volatile.Read(ref _active) == 0)
                {
                    return;
                }

                lock (DeliveryLock)
                {
                    if (Volatile.Read(ref _active) == 0 || inputEvent.Sequence <= SnapshotSequence)
                    {
                        return;
                    }

                    try
                    {
                        _mirror.OnInput(inputEvent);
                    }
                    catch
                    {
                        // Fault-isolate subscriber.
                    }
                }
            }

            public void DeliverStateChanged(TerminalMirrorStateEvent stateEvent)
            {
                if (Volatile.Read(ref _active) == 0)
                {
                    return;
                }

                lock (DeliveryLock)
                {
                    if (Volatile.Read(ref _active) == 0 || stateEvent.Sequence <= SnapshotSequence)
                    {
                        return;
                    }

                    try
                    {
                        _mirror.OnStateChanged(stateEvent);
                    }
                    catch
                    {
                        // Fault-isolate subscriber.
                    }
                }
            }

            public void Dispose()
            {
                if (Interlocked.Exchange(ref _active, 0) == 1)
                {
                    _owner.RemoveMirror(this);
                }
            }
        }
    }
}
