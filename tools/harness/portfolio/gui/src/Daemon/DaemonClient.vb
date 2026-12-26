Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.IO.Pipes
Imports System.Linq
Imports System.Text.Json.Serialization
Imports System.Threading

''' <summary>
''' Event arguments raised when DaemonClient transitions between health states.
''' </summary>
Public NotInheritable Class DaemonHealthChangedEventArgs
    Inherits EventArgs

    Public ReadOnly Property PreviousState As DaemonHealthState
    Public ReadOnly Property CurrentState As DaemonHealthState
    Public ReadOnly Property Detail As String
    Public ReadOnly Property TimestampUtc As DateTime
    Public ReadOnly Property ReconnectAttempt As Integer
    Public ReadOnly Property DaemonPid As Integer

    Public Sub New(
        previousState As DaemonHealthState,
        currentState As DaemonHealthState,
        detail As String,
        timestampUtc As DateTime,
        reconnectAttempt As Integer,
        daemonPid As Integer)

        Me.PreviousState = previousState
        Me.CurrentState = currentState
        Me.Detail = If(detail, "")
        Me.TimestampUtc = timestampUtc
        Me.ReconnectAttempt = reconnectAttempt
        Me.DaemonPid = daemonPid
    End Sub
End Class

''' <summary>
''' Event arguments raised when DaemonClient applies a full or resync state snapshot.
''' </summary>
Public NotInheritable Class DaemonSnapshotEventArgs
    Inherits EventArgs

    Public ReadOnly Property Snapshot As DaemonStateSnapshot
    Public ReadOnly Property IsResync As Boolean
    Public ReadOnly Property Reason As String
    Public ReadOnly Property ReceivedUtc As DateTime

    Public Sub New(
        snapshot As DaemonStateSnapshot,
        isResync As Boolean,
        reason As String,
        receivedUtc As DateTime)

        Me.Snapshot = snapshot
        Me.IsResync = isResync
        Me.Reason = If(reason, "")
        Me.ReceivedUtc = receivedUtc
    End Sub
End Class

''' <summary>
''' Event arguments raised when DaemonClient receives an ordered delta event from the daemon.
''' </summary>
Public NotInheritable Class DaemonDeltaEventArgs
    Inherits EventArgs

    Public ReadOnly Property Delta As DaemonEvent
    Public ReadOnly Property ReceivedUtc As DateTime

    Public Sub New(delta As DaemonEvent, receivedUtc As DateTime)
        Me.Delta = delta
        Me.ReceivedUtc = receivedUtc
    End Sub
End Class

''' <summary>
''' Configuration options for DaemonClient.
''' </summary>
Public NotInheritable Class DaemonClientOptions
    Public Property PortfolioRoot As String = ""
    Public Property ExecutablePath As String = ""
    Public Property AutoStart As Boolean = True
    Public Property InitialStayAlive As Boolean = False
    Public Property ConnectTimeoutMs As Integer = 2000
    Public Property HandshakeTimeoutMs As Integer = 5000
    Public Property CommandTimeoutMs As Integer = 120000
    Public Property UrgentTimeoutMs As Integer = 15000
    Public Property InitialBackoffMs As Integer = DaemonClient.DefaultInitialBackoffMs
    Public Property MaxBackoffMs As Integer = DaemonClient.DefaultMaxBackoffMs
    Public Property BackoffMultiplier As Double = DaemonClient.DefaultBackoffMultiplier
    Public Property JitterFraction As Double = 0.15
    Public Property LauncherFunc As Func(Of CancellationToken, Task(Of DaemonLaunchResult)) = Nothing
End Class

''' <summary>
''' Resilient per-user Named Pipe client for the PQShell control daemon.
''' Silently auto-starts the daemon via DaemonLauncher when unreachable, performs hello/welcome,
''' snapshot and sinceSeq delta-replay handshakes (resetting on daemonPid epoch changes), handles
''' live gap resyncs, drives the Connected / Syncing / Updating / Reconnecting health state machine
''' with bounded exponential backoff across restarts without throwing unhandled exceptions, and
''' exposes typed async command APIs for Urgent, Mutation, Read/Probe, and stayAlive controls.
''' </summary>
Public NotInheritable Class DaemonClient
    Implements IDisposable

    Public Const DefaultInitialBackoffMs As Integer = 200
    Public Const DefaultMaxBackoffMs As Integer = 5000
    Public Const DefaultBackoffMultiplier As Double = 2.0

    Private Shared ReadOnly Utf8NoBom As New UTF8Encoding(False)
    Private Shared ReadOnly PayloadJsonOptions As New JsonSerializerOptions With {
        .PropertyNameCaseInsensitive = True
    }

    Private NotInheritable Class PendingRequest
        Public Property ExpectedMessageType As String = ""
        Public Property Completion As TaskCompletionSource(Of DaemonEnvelope)
    End Class

    Private NotInheritable Class HandshakeOutcome
        Public Property Ok As Boolean = False
        Public Property DaemonPid As Integer = 0
    End Class

    Private ReadOnly _options As DaemonClientOptions
    Private ReadOnly _portfolioRoot As String
    Private ReadOnly _pipeName As String
    Private ReadOnly _stateLock As New Object()
    Private ReadOnly _pendingLock As New Object()
    Private ReadOnly _writeGate As New SemaphoreSlim(1, 1)
    Private ReadOnly _pendingRequests As New Dictionary(Of String, PendingRequest)(StringComparer.Ordinal)
    Private ReadOnly _random As New Random()

    Private _lifecycleCts As CancellationTokenSource = Nothing
    Private _loopTask As Task = Nothing
    Private _activePipe As NamedPipeClientStream = Nothing
    Private _connectedSignal As New TaskCompletionSource(Of Boolean)(TaskCreationOptions.RunContinuationsAsynchronously)

    Private _running As Boolean = False
    Private _disposed As Boolean = False
    Private _healthState As DaemonHealthState = DaemonHealthState.Reconnecting
    Private _healthDetail As String = "Initializing daemon connection.."
    Private _lastSyncUtc As DateTime? = Nothing
    Private _lastSeq As Long = 0L
    Private _lastDaemonPid As Integer = 0
    Private _daemonPid As Integer = 0
    Private _daemonVersion As String = ""
    Private _clientId As String = ""
    Private _stayAlive As Boolean = False
    Private _desiredStayAlive As Boolean? = Nothing
    Private _connectedClientCount As Integer = 0
    Private _reconnectAttempt As Integer = 0
    Private _hasSyncedSnapshot As Boolean = False
    Private _lastSnapshot As DaemonStateSnapshot = Nothing
    Private _expectingUpdatingDisconnect As Boolean = False
    Private _lastShutdownReason As String = ""
    Private _resyncInFlight As Integer = 0
    Private _reqCounter As Long = 0L

    Public Event HealthChanged As EventHandler(Of DaemonHealthChangedEventArgs)
    Public Event SnapshotReceived As EventHandler(Of DaemonSnapshotEventArgs)
    Public Event DeltaReceived As EventHandler(Of DaemonDeltaEventArgs)
    Public Event ClientError As EventHandler(Of Exception)

    Public Sub New(Optional options As DaemonClientOptions = Nothing)
        _options = If(options, New DaemonClientOptions())
        Dim rawRoot = If(String.IsNullOrWhiteSpace(_options.PortfolioRoot),
            PortfolioState.PortfolioRoot,
            _options.PortfolioRoot.Trim())
        _portfolioRoot = System.IO.Path.GetFullPath(rawRoot)
        _pipeName = DaemonProtocol.GetPipeName(_portfolioRoot)
        _stayAlive = _options.InitialStayAlive
        If _options.InitialStayAlive Then
            _desiredStayAlive = True
        End If
    End Sub

    Public ReadOnly Property PortfolioRoot As String
        Get
            Return _portfolioRoot
        End Get
    End Property

    Public ReadOnly Property PipeName As String
        Get
            Return _pipeName
        End Get
    End Property

    Public ReadOnly Property HealthState As DaemonHealthState
        Get
            SyncLock _stateLock
                Return _healthState
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property HealthDetail As String
        Get
            SyncLock _stateLock
                Return _healthDetail
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property LastSyncUtc As DateTime?
        Get
            SyncLock _stateLock
                Return _lastSyncUtc
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property LastSeq As Long
        Get
            SyncLock _stateLock
                Return _lastSeq
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property DaemonPid As Integer
        Get
            SyncLock _stateLock
                Return _daemonPid
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property DaemonVersion As String
        Get
            SyncLock _stateLock
                Return _daemonVersion
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property ClientId As String
        Get
            SyncLock _stateLock
                Return _clientId
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property StayAlive As Boolean
        Get
            SyncLock _stateLock
                Return _stayAlive
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property ConnectedClientCount As Integer
        Get
            SyncLock _stateLock
                Return _connectedClientCount
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property ReconnectAttempt As Integer
        Get
            SyncLock _stateLock
                Return _reconnectAttempt
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property LastSnapshot As DaemonStateSnapshot
        Get
            SyncLock _stateLock
                Return _lastSnapshot
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property IsConnected As Boolean
        Get
            SyncLock _stateLock
                Return _healthState = DaemonHealthState.Connected AndAlso
                       _activePipe IsNot Nothing AndAlso
                       _activePipe.IsConnected
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property IsRunning As Boolean
        Get
            SyncLock _stateLock
                Return _running AndAlso Not _disposed
            End SyncLock
        End Get
    End Property

    ' ---- pure backoff calculator ----

    Public Shared Function ComputeBackoffDelayMs(
        attempt As Integer,
        Optional initialMs As Integer = DefaultInitialBackoffMs,
        Optional maxMs As Integer = DefaultMaxBackoffMs,
        Optional multiplier As Double = DefaultBackoffMultiplier,
        Optional jitterFraction As Double = 0.0,
        Optional randomUnit As Double = 0.5) As Integer

        Dim safeInitial = Math.Max(50, initialMs)
        Dim safeMax = Math.Max(safeInitial, maxMs)
        Dim safeMult = If(multiplier < 1.0 OrElse Double.IsNaN(multiplier) OrElse Double.IsInfinity(multiplier), 1.0, multiplier)
        Dim safeAttempt = Math.Max(1, attempt)

        Dim scaled As Double
        If safeAttempt = 1 Then
            scaled = safeInitial
        Else
            Dim exponent = Math.Min(30, safeAttempt - 1)
            scaled = safeInitial * Math.Pow(safeMult, exponent)
            If Double.IsNaN(scaled) OrElse Double.IsInfinity(scaled) OrElse scaled > safeMax Then
                scaled = safeMax
            End If
        End If

        Dim baseDelay = Math.Min(CDbl(safeMax), Math.Max(CDbl(safeInitial), scaled))
        Dim clampedJitter = Math.Max(0.0, Math.Min(0.5, jitterFraction))
        If clampedJitter > 0.0 Then
            Dim u = Math.Max(0.0, Math.Min(1.0, randomUnit))
            Dim factor = 1.0 + ((u * 2.0 - 1.0) * clampedJitter)
            baseDelay *= factor
        End If

        Dim minFloor = Math.Max(50, safeInitial \ 2)
        Dim rounded = CInt(Math.Round(baseDelay))
        Return Math.Max(minFloor, Math.Min(safeMax, rounded))
    End Function

    ' ---- lifecycle ----

    Public Function StartAsync(Optional cancellationToken As CancellationToken = Nothing) As Task
        Dim startLoop = False
        Dim ctsToUse As CancellationTokenSource = Nothing
        SyncLock _stateLock
            If _disposed Then Throw New ObjectDisposedException(NameOf(DaemonClient))
            If Not _running Then
                _running = True
                _lifecycleCts = If(cancellationToken.CanBeCanceled,
                    CancellationTokenSource.CreateLinkedTokenSource(cancellationToken),
                    New CancellationTokenSource())
                ctsToUse = _lifecycleCts
                startLoop = True
            End If
        End SyncLock

        If startLoop Then
            TransitionHealth(DaemonHealthState.Syncing, "Connecting to daemon..")
            Dim loopCts = ctsToUse
            Dim loopTask = Task.Run(Function() RunConnectionLoopAsync(loopCts.Token))
            SyncLock _stateLock
                _loopTask = loopTask
            End SyncLock
        End If
        Return Task.CompletedTask
    End Function

    Public Async Function ConnectAndWaitAsync(
        Optional timeout As TimeSpan = Nothing,
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of Boolean)

        Await StartAsync(cancellationToken).ConfigureAwait(False)
        If IsConnected Then Return True

        Dim effectiveTimeout = If(timeout <= TimeSpan.Zero, TimeSpan.FromSeconds(8), timeout)
        Dim signalTask As Task(Of Boolean)
        SyncLock _stateLock
            If _healthState = DaemonHealthState.Connected AndAlso _activePipe IsNot Nothing AndAlso _activePipe.IsConnected Then
                Return True
            End If
            signalTask = _connectedSignal.Task
        End SyncLock

        Using delayCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken)
            Dim delayTask = Task.Delay(effectiveTimeout, delayCts.Token)
            Dim winner = Await Task.WhenAny(signalTask, delayTask).ConfigureAwait(False)
            delayCts.Cancel()
            If winner Is signalTask Then
                Return IsConnected
            End If
            Return False
        End Using
    End Function

    Public Async Function StopAsync() As Task
        Dim ctsToCancel As CancellationTokenSource = Nothing
        Dim pipeToClose As NamedPipeClientStream = Nothing
        Dim loopToWait As Task = Nothing

        SyncLock _stateLock
            If Not _running AndAlso _lifecycleCts Is Nothing Then Return
            _running = False
            ctsToCancel = _lifecycleCts
            _lifecycleCts = Nothing
            pipeToClose = _activePipe
            _activePipe = Nothing
            loopToWait = _loopTask
            _loopTask = Nothing
        End SyncLock

        If ctsToCancel IsNot Nothing Then
            Try
                ctsToCancel.Cancel()
            Catch
            End Try
        End If

        DisposePipeQuietly(pipeToClose)
        FailPendingRequests("Daemon client stopped.")

        If loopToWait IsNot Nothing Then
            Try
                Await Task.WhenAny(loopToWait, Task.Delay(TimeSpan.FromSeconds(2))).ConfigureAwait(False)
            Catch
            End Try
        End If

        If ctsToCancel IsNot Nothing Then
            Try
                ctsToCancel.Dispose()
            Catch
            End Try
        End If
    End Function

    Public Sub Dispose() Implements IDisposable.Dispose
        SyncLock _stateLock
            If _disposed Then Return
            _disposed = True
        End SyncLock
        Try
            StopAsync().GetAwaiter().GetResult()
        Catch
        End Try
        Try
            _writeGate.Dispose()
        Catch
        End Try
    End Sub

    ' ---- typed async command APIs ----

    Public Function SendUrgentAsync(
        verb As String,
        Optional arguments As IEnumerable(Of String) = Nothing,
        Optional targetRepoKey As String = "",
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of DaemonActionResult)

        ValidateVerbLane(verb, DaemonCommandLane.Urgent)
        Dim req = BuildActionRequest(verb, arguments, targetRepoKey)
        Return SendActionCommandAsync(req, DaemonCommandLane.Urgent, _options.UrgentTimeoutMs, cancellationToken)
    End Function

    Public Function SendMutationAsync(
        verb As String,
        Optional arguments As IEnumerable(Of String) = Nothing,
        Optional targetRepoKey As String = "",
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of DaemonActionResult)

        ValidateVerbLane(verb, DaemonCommandLane.Mutation)
        Dim req = BuildActionRequest(verb, arguments, targetRepoKey)
        Return SendMutationAsync(req, cancellationToken)
    End Function

    Public Function SendMutationAsync(
        request As DaemonActionRequest,
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of DaemonActionResult)

        If request Is Nothing Then
            Throw New ArgumentNullException(NameOf(request))
        End If
        ValidateVerbLane(request.Verb, DaemonCommandLane.Mutation)
        If String.IsNullOrWhiteSpace(request.RequestId) Then
            request.RequestId = NextRequestId("mut")
        End If
        If String.IsNullOrWhiteSpace(request.ClientId) Then
            request.ClientId = ClientId
        End If
        Return SendActionCommandAsync(request, DaemonCommandLane.Mutation, _options.CommandTimeoutMs, cancellationToken)
    End Function

    Public Function RequestReadAsync(
        verb As String,
        Optional arguments As IEnumerable(Of String) = Nothing,
        Optional targetRepoKey As String = "",
        Optional coalesceKey As String = "",
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of DaemonActionResult)

        ValidateVerbLane(verb, DaemonCommandLane.ReadProbe)
        Dim req = BuildActionRequest(verb, arguments, targetRepoKey, coalesceKey)
        Return SendActionCommandAsync(req, DaemonCommandLane.ReadProbe, _options.CommandTimeoutMs, cancellationToken)
    End Function

    Public Async Function SetStayAliveAsync(
        enabled As Boolean,
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of Boolean)

        SyncLock _stateLock
            _desiredStayAlive = enabled
        End SyncLock

        Dim reqId = NextRequestId("stay")
        Dim env = DaemonProtocol.CreateRequest(
            DaemonMessageTypes.SetStayAlive,
            reqId,
            New With {.stayAlive = enabled})

        Dim reply = Await SendAndWaitAsync(env, DaemonMessageTypes.SetStayAlive, _options.UrgentTimeoutMs, cancellationToken).ConfigureAwait(False)
        If reply Is Nothing OrElse Not reply.Ok Then Return False

        SyncLock _stateLock
            _stayAlive = enabled
        End SyncLock
        Return True
    End Function

    Public Async Function RequestSnapshotAsync(
        Optional refresh As Boolean = False,
        Optional cancellationToken As CancellationToken = Nothing) As Task(Of DaemonStateSnapshot)

        Dim reqId = NextRequestId("snap")
        Dim env = DaemonProtocol.CreateRequest(
            DaemonMessageTypes.SnapshotRequest,
            reqId,
            New With {.refresh = refresh})

        Dim reply = Await SendAndWaitAsync(env, DaemonMessageTypes.Snapshot, _options.CommandTimeoutMs, cancellationToken).ConfigureAwait(False)
        If reply Is Nothing OrElse Not reply.Ok Then Return Nothing

        Dim snap = ParseSnapshot(reply)
        If snap Is Nothing Then Return Nothing

        ApplySnapshot(snap, reply.Seq, isResync:=False, reason:="on-demand-snapshot")
        Return snap
    End Function

    Public Async Function PingAsync(Optional cancellationToken As CancellationToken = Nothing) As Task(Of Boolean)
        Dim reqId = NextRequestId("ping")
        Dim env = DaemonProtocol.CreateRequest(DaemonMessageTypes.Ping, reqId)
        Dim reply = Await SendAndWaitAsync(env, DaemonMessageTypes.Pong, _options.UrgentTimeoutMs, cancellationToken).ConfigureAwait(False)
        If reply Is Nothing OrElse Not reply.Ok Then Return False
        Return String.Equals(reply.MessageType, DaemonMessageTypes.Pong, StringComparison.Ordinal)
    End Function

    ' ---- connection, handshake, replay/resync, and auto-reconnect loop ----

    Private Async Function RunConnectionLoopAsync(loopCt As CancellationToken) As Task
        While Not loopCt.IsCancellationRequested
            Dim pipe As NamedPipeClientStream = Nothing
            Dim reader As StreamReader = Nothing
            Dim handshakeSucceeded = False
            Try
                If _options.AutoStart Then
                    Dim launchResult = Await EnsureDaemonAvailableAsync(loopCt).ConfigureAwait(False)
                    If loopCt.IsCancellationRequested Then Exit While
                    If launchResult IsNot Nothing AndAlso Not launchResult.Success Then
                        Throw New IOException(If(String.IsNullOrWhiteSpace(launchResult.ErrorMessage), "Daemon auto-start failed.", launchResult.ErrorMessage))
                    End If
                End If

                pipe = DaemonProtocol.CreateClientPipe(_pipeName)
                Dim connectTimeout = Math.Max(100, _options.ConnectTimeoutMs)
                Using connectCts = CancellationTokenSource.CreateLinkedTokenSource(loopCt)
                    connectCts.CancelAfter(connectTimeout)
                    Await pipe.ConnectAsync(connectTimeout, connectCts.Token).ConfigureAwait(False)
                End Using

                TransitionHealth(DaemonHealthState.Syncing, "Syncing with daemon..")
                reader = New StreamReader(pipe, Utf8NoBom, detectEncodingFromByteOrderMarks:=False, bufferSize:=8192, leaveOpen:=True)

                Dim handshake = Await PerformHandshakeAsync(pipe, reader, loopCt).ConfigureAwait(False)
                If handshake Is Nothing OrElse Not handshake.Ok Then
                    Throw New IOException("Daemon handshake failed.")
                End If
                Dim welcomePid = handshake.DaemonPid

                SyncLock _stateLock
                    _activePipe = pipe
                    _reconnectAttempt = 0
                    _lastDaemonPid = If(welcomePid > 0, welcomePid, _lastDaemonPid)
                    _lastSyncUtc = DateTime.UtcNow
                    _expectingUpdatingDisconnect = False
                    _lastShutdownReason = ""
                End SyncLock

                handshakeSucceeded = True
                TransitionHealth(DaemonHealthState.Connected, "Connected to daemon.")
                SignalConnected()

                ' Re-assert caller's stayAlive preference after a daemon restart if it drifted.
                Dim stayAliveToSync As Boolean? = Nothing
                SyncLock _stateLock
                    If _desiredStayAlive.HasValue AndAlso _desiredStayAlive.Value <> _stayAlive Then
                        stayAliveToSync = _desiredStayAlive.Value
                    End If
                End SyncLock
                If stayAliveToSync.HasValue Then
                    Dim ignored = Task.Run(Function() SetStayAliveAsync(stayAliveToSync.Value, loopCt))
                End If

                Await ReadLoopAsync(pipe, reader, loopCt).ConfigureAwait(False)
            Catch ex As OperationCanceledException
                If loopCt.IsCancellationRequested Then Exit While
                RaiseClientError(ex)
            Catch ex As Exception
                RaiseClientError(ex)
            Finally
                SyncLock _stateLock
                    If _activePipe Is pipe Then _activePipe = Nothing
                End SyncLock
                DisposeReaderQuietly(reader)
                DisposePipeQuietly(pipe)
                FailPendingRequests("Daemon connection closed.")
                If handshakeSucceeded Then
                    ResetConnectedSignal()
                End If
            End Try

            If loopCt.IsCancellationRequested Then Exit While

            Dim attempt As Integer
            Dim updatingReconnect As Boolean
            Dim shutdownReason As String
            SyncLock _stateLock
                _reconnectAttempt += 1
                attempt = _reconnectAttempt
                updatingReconnect = _expectingUpdatingDisconnect
                _expectingUpdatingDisconnect = False
                shutdownReason = _lastShutdownReason
                _lastShutdownReason = ""
            End SyncLock

            Dim detail = If(updatingReconnect,
                "Daemon updating - reconnecting (attempt " & attempt.ToString(CultureInfo.InvariantCulture) & ")..",
                If(Not String.IsNullOrWhiteSpace(shutdownReason),
                   "Daemon disconnected (" & shutdownReason & ") - reconnecting (attempt " & attempt.ToString(CultureInfo.InvariantCulture) & ")..",
                   "Reconnecting to daemon (attempt " & attempt.ToString(CultureInfo.InvariantCulture) & ").."))
            TransitionHealth(DaemonHealthState.Reconnecting, detail)

            Dim delayMs = NextBackoffDelayMs(attempt)
            Try
                Await Task.Delay(delayMs, loopCt).ConfigureAwait(False)
            Catch ex As OperationCanceledException
                Exit While
            End Try
        End While
    End Function

    Private Async Function EnsureDaemonAvailableAsync(ct As CancellationToken) As Task(Of DaemonLaunchResult)
        If _options.LauncherFunc IsNot Nothing Then
            Return Await _options.LauncherFunc(ct).ConfigureAwait(False)
        End If
        Dim launchOpts As New DaemonLaunchOptions With {
            .PortfolioRoot = _portfolioRoot,
            .ExecutablePath = _options.ExecutablePath,
            .StayAlive = If(_desiredStayAlive.HasValue, _desiredStayAlive.Value, _stayAlive)
        }
        Return Await DaemonLauncher.EnsureDaemonRunningAsync(launchOpts, ct).ConfigureAwait(False)
    End Function

    Private Async Function PerformHandshakeAsync(
        pipe As NamedPipeClientStream,
        reader As StreamReader,
        ct As CancellationToken) As Task(Of HandshakeOutcome)

        Dim welcomeDaemonPid = 0
        Dim hsTimeout = Math.Max(500, _options.HandshakeTimeoutMs)
        Using hsCts = CancellationTokenSource.CreateLinkedTokenSource(ct)
            hsCts.CancelAfter(hsTimeout)

            ' 1. hello -> welcome
            Dim helloId = NextRequestId("hello")
            Dim helloEnv = DaemonProtocol.CreateRequest(DaemonMessageTypes.Hello, helloId, New With {.client = "PQShell"})
            Await WriteFrameRawAsync(pipe, helloEnv, hsCts.Token).ConfigureAwait(False)

            Dim welcomeEnv = Await ReadUntilHandshakeReplyAsync(reader, helloId, DaemonMessageTypes.Welcome, hsCts.Token).ConfigureAwait(False)
            If welcomeEnv Is Nothing OrElse Not welcomeEnv.Ok Then Return New HandshakeOutcome With {.Ok = False}
            ParseWelcomeMetadata(welcomeEnv, welcomeDaemonPid)

            ' Reset sequence epoch when connecting to a new daemon PID (ring buffer restarts at 0/1).
            Dim needFullSnapshot As Boolean
            Dim resumeSinceSeq As Long
            SyncLock _stateLock
                needFullSnapshot = (Not _hasSyncedSnapshot) OrElse (_lastDaemonPid > 0 AndAlso welcomeDaemonPid > 0 AndAlso _lastDaemonPid <> welcomeDaemonPid)
                If needFullSnapshot Then
                    _lastSeq = 0L
                End If
                resumeSinceSeq = _lastSeq
            End SyncLock

            ' 2. Fetch full snapshot when first connecting or after a daemon restart.
            If needFullSnapshot Then
                Dim snapId = NextRequestId("snap")
                Dim snapReq = DaemonProtocol.CreateRequest(DaemonMessageTypes.SnapshotRequest, snapId, New With {.refresh = False})
                Await WriteFrameRawAsync(pipe, snapReq, hsCts.Token).ConfigureAwait(False)

                Dim snapEnv = Await ReadUntilHandshakeReplyAsync(reader, snapId, DaemonMessageTypes.Snapshot, hsCts.Token).ConfigureAwait(False)
                If snapEnv Is Nothing OrElse Not snapEnv.Ok Then Return New HandshakeOutcome With {.Ok = False}
                Dim snap = ParseSnapshot(snapEnv)
                If snap IsNot Nothing Then
                    ApplySnapshot(snap, snapEnv.Seq, isResync:=_hasSyncedSnapshot, reason:="initial-or-restart-sync")
                    SyncLock _stateLock
                        resumeSinceSeq = _lastSeq
                    End SyncLock
                End If
            End If

            ' 3. subscribe with sinceSeq delta replay and autoSnapshot gap fallback.
            Dim subId = NextRequestId("sub")
            Dim subReq = DaemonProtocol.CreateRequest(
                DaemonMessageTypes.Subscribe,
                subId,
                New With {
                    .sinceSeq = resumeSinceSeq,
                    .autoSnapshot = True
                })
            Await WriteFrameRawAsync(pipe, subReq, hsCts.Token).ConfigureAwait(False)

            Dim resyncReason = ""
            While Not hsCts.Token.IsCancellationRequested
                Dim env = Await ReadNextEnvelopeAsync(reader, hsCts.Token).ConfigureAwait(False)
                If env Is Nothing Then Return New HandshakeOutcome With {.Ok = False}

                Dim msgType = If(env.MessageType, "").Trim()
                If msgType = DaemonMessageTypes.DeltaEvent Then
                    ApplyDeltaEnvelope(env, allowResyncTrigger:=False)
                ElseIf msgType = DaemonMessageTypes.ResyncRequired AndAlso String.Equals(env.RequestId, subId, StringComparison.Ordinal) Then
                    resyncReason = TryGetJsonString(env.Payload, "reason")
                ElseIf msgType = DaemonMessageTypes.Snapshot AndAlso String.Equals(env.RequestId, subId, StringComparison.Ordinal) Then
                    Dim resyncSnap = ParseSnapshot(env)
                    If resyncSnap IsNot Nothing Then
                        ApplySnapshot(resyncSnap, env.Seq, isResync:=True, reason:=If(String.IsNullOrWhiteSpace(resyncReason), "seq-gap-resync", resyncReason))
                    End If
                    ' DaemonPipeServer sends resync.required followed by snapshot with no trailing subscribe ack.
                    Return New HandshakeOutcome With {.Ok = True, .DaemonPid = welcomeDaemonPid}
                ElseIf msgType = DaemonMessageTypes.Subscribe AndAlso String.Equals(env.RequestId, subId, StringComparison.Ordinal) Then
                    Return New HandshakeOutcome With {.Ok = env.Ok, .DaemonPid = welcomeDaemonPid}
                ElseIf msgType = DaemonMessageTypes.ErrorMessage AndAlso String.Equals(env.RequestId, subId, StringComparison.Ordinal) Then
                    Return New HandshakeOutcome With {.Ok = False}
                Else
                    HandleControlBroadcast(env)
                End If
            End While
        End Using

        Return New HandshakeOutcome With {.Ok = False}
    End Function

    Private Async Function ReadUntilHandshakeReplyAsync(
        reader As StreamReader,
        expectedRequestId As String,
        expectedMessageType As String,
        ct As CancellationToken) As Task(Of DaemonEnvelope)

        While Not ct.IsCancellationRequested
            Dim env = Await ReadNextEnvelopeAsync(reader, ct).ConfigureAwait(False)
            If env Is Nothing Then Return Nothing
            Dim msgType = If(env.MessageType, "").Trim()
            If String.Equals(env.RequestId, expectedRequestId, StringComparison.Ordinal) Then
                If String.Equals(msgType, expectedMessageType, StringComparison.Ordinal) Then Return env
                If String.Equals(msgType, DaemonMessageTypes.ErrorMessage, StringComparison.Ordinal) Then Return env
            End If
            HandleControlBroadcast(env)
        End While
        Return Nothing
    End Function

    Private Async Function ReadLoopAsync(
        pipe As NamedPipeClientStream,
        reader As StreamReader,
        ct As CancellationToken) As Task

        While Not ct.IsCancellationRequested AndAlso pipe.IsConnected
            Dim env = Await ReadNextEnvelopeAsync(reader, ct).ConfigureAwait(False)
            If env Is Nothing Then Exit While
            HandleIncomingEnvelope(env)
        End While
    End Function

    Private Sub HandleIncomingEnvelope(env As DaemonEnvelope)
        If env Is Nothing Then Return
        Dim msgType = If(env.MessageType, "").Trim()

        If Not String.IsNullOrEmpty(env.RequestId) Then
            Dim pending As PendingRequest = Nothing
            SyncLock _pendingLock
                If _pendingRequests.TryGetValue(env.RequestId, pending) Then
                    If String.Equals(msgType, pending.ExpectedMessageType, StringComparison.Ordinal) OrElse
                       String.Equals(msgType, DaemonMessageTypes.ErrorMessage, StringComparison.Ordinal) Then
                        _pendingRequests.Remove(env.RequestId)
                    Else
                        pending = Nothing
                    End If
                End If
            End SyncLock
            If pending IsNot Nothing Then
                pending.Completion.TrySetResult(env)
                Return
            End If
        End If

        Select Case msgType
            Case DaemonMessageTypes.DeltaEvent
                ApplyDeltaEnvelope(env, allowResyncTrigger:=True)
            Case DaemonMessageTypes.ResyncRequired
                Dim reason = TryGetJsonString(env.Payload, "reason")
                TriggerGapResync(If(String.IsNullOrWhiteSpace(reason), "resync-required", reason))
            Case DaemonMessageTypes.Snapshot
                Dim snap = ParseSnapshot(env)
                If snap IsNot Nothing Then
                    ApplySnapshot(snap, env.Seq, isResync:=True, reason:="server-snapshot")
                End If
            Case Else
                HandleControlBroadcast(env)
        End Select
    End Sub

    Private Sub HandleControlBroadcast(env As DaemonEnvelope)
        If env Is Nothing Then Return
        Dim msgType = If(env.MessageType, "").Trim()
        Select Case msgType
            Case DaemonMessageTypes.HealthChanged
                Dim detail = TryGetJsonString(env.Payload, "detail")
                Dim stayOpt = TryGetJsonBool(env.Payload, "stayAlive")
                Dim countOpt = TryGetJsonInt(env.Payload, "clientCount")
                Dim pidOpt = TryGetJsonInt(env.Payload, "daemonPid")
                SyncLock _stateLock
                    If stayOpt.HasValue Then _stayAlive = stayOpt.Value
                    If countOpt.HasValue Then _connectedClientCount = countOpt.Value
                    If pidOpt.HasValue AndAlso pidOpt.Value > 0 Then _daemonPid = pidOpt.Value
                End SyncLock
                Dim healthText = TryGetJsonString(env.Payload, "health")
                Dim parsedState As DaemonHealthState
                If Not String.IsNullOrWhiteSpace(healthText) AndAlso [Enum].TryParse(healthText, ignoreCase:=True, parsedState) Then
                    TransitionHealth(parsedState, detail)
                End If

            Case DaemonMessageTypes.DaemonUpdating
                Dim reason = TryGetJsonString(env.Payload, "reason")
                SyncLock _stateLock
                    _expectingUpdatingDisconnect = True
                End SyncLock
                TransitionHealth(
                    DaemonHealthState.Updating,
                    If(String.IsNullOrWhiteSpace(reason), "Daemon is updating..", "Daemon updating: " & reason))

            Case DaemonMessageTypes.DaemonShutdown
                Dim reason = TryGetJsonString(env.Payload, "reason")
                SyncLock _stateLock
                    _lastShutdownReason = If(reason, "")
                End SyncLock
        End Select
    End Sub

    Private Sub ApplyDeltaEnvelope(env As DaemonEnvelope, allowResyncTrigger As Boolean)
        Dim evt = ParseDeltaEvent(env)
        If evt Is Nothing Then Return

        Dim needResync = False
        Dim shouldRaise = False
        Dim nowUtc = DateTime.UtcNow
        SyncLock _stateLock
            If evt.Seq > 0L AndAlso evt.Seq <= _lastSeq Then
                Return
            End If
            If allowResyncTrigger AndAlso _lastSeq > 0L AndAlso evt.Seq > _lastSeq + 1L Then
                needResync = True
            Else
                If evt.Seq > _lastSeq Then _lastSeq = evt.Seq
                _lastSyncUtc = nowUtc
                shouldRaise = True
            End If
        End SyncLock

        If needResync Then
            TriggerGapResync("live-seq-gap")
            Return
        End If
        If shouldRaise Then
            RaiseDeltaReceived(evt, nowUtc)
        End If
    End Sub

    Private Sub ApplySnapshot(snap As DaemonStateSnapshot, envelopeSeq As Long, isResync As Boolean, reason As String)
        Dim nowUtc = DateTime.UtcNow
        Dim seqValue = If(snap.Seq > envelopeSeq, snap.Seq, envelopeSeq)
        SyncLock _stateLock
            _lastSnapshot = snap
            If seqValue > _lastSeq OrElse isResync OrElse Not _hasSyncedSnapshot Then
                _lastSeq = seqValue
            End If
            _hasSyncedSnapshot = True
            _lastSyncUtc = nowUtc
        End SyncLock
        RaiseSnapshotReceived(snap, isResync, reason, nowUtc)
    End Sub

    Private Sub TriggerGapResync(reason As String)
        If Interlocked.CompareExchange(_resyncInFlight, 1, 0) <> 0 Then Return
        TransitionHealth(DaemonHealthState.Syncing, "Resyncing snapshot (" & reason & ")..")
        Dim ignored = Task.Run(Async Function() As Task
                                   Try
                                       Dim reqId = NextRequestId("resync")
                                       Dim req = DaemonProtocol.CreateRequest(DaemonMessageTypes.SnapshotRequest, reqId, New With {.refresh = False})
                                       Dim reply = Await SendAndWaitAsync(req, DaemonMessageTypes.Snapshot, _options.CommandTimeoutMs, CancellationToken.None).ConfigureAwait(False)
                                       If reply IsNot Nothing AndAlso reply.Ok Then
                                           Dim snap = ParseSnapshot(reply)
                                           If snap IsNot Nothing Then
                                               ApplySnapshot(snap, reply.Seq, isResync:=True, reason:=reason)
                                               If IsConnected OrElse HealthState = DaemonHealthState.Syncing Then
                                                   TransitionHealth(DaemonHealthState.Connected, "Snapshot resynced.")
                                               End If
                                           End If
                                       End If
                                   Catch ex As Exception
                                       RaiseClientError(ex)
                                   Finally
                                       Interlocked.Exchange(_resyncInFlight, 0)
                                   End Try
                               End Function)
    End Sub

    ' ---- low-level request/response helpers ----

    Private Async Function SendActionCommandAsync(
        request As DaemonActionRequest,
        expectedLane As DaemonCommandLane,
        timeoutMs As Integer,
        cancellationToken As CancellationToken) As Task(Of DaemonActionResult)

        Dim reqId = If(String.IsNullOrWhiteSpace(request.RequestId), NextRequestId("cmd"), request.RequestId)
        request.RequestId = reqId

        Dim env = DaemonProtocol.CreateRequest(DaemonMessageTypes.CommandRequest, reqId, request)
        Dim reply = Await SendAndWaitAsync(env, DaemonMessageTypes.CommandResponse, timeoutMs, cancellationToken).ConfigureAwait(False)
        If reply Is Nothing Then
            Return BuildDisconnectedActionResult(request, expectedLane, "Daemon is not connected.")
        End If

        If reply.Payload.HasValue AndAlso reply.Payload.Value.ValueKind = JsonValueKind.Object Then
            Try
                Dim parsed = JsonSerializer.Deserialize(Of DaemonActionResult)(reply.Payload.Value.GetRawText(), PayloadJsonOptions)
                If parsed IsNot Nothing Then
                    Return parsed
                End If
            Catch
            End Try
        End If

        Return New DaemonActionResult With {
            .RequestId = reqId,
            .Verb = request.Verb,
            .Lane = expectedLane,
            .Ok = reply.Ok,
            .ExitCode = If(reply.Ok, 0, 1),
            .ErrorOutput = If(reply.Ok, "", reply.ErrorMessage),
            .Message = If(String.IsNullOrWhiteSpace(reply.ErrorMessage), If(reply.Ok, "OK", "Command failed."), reply.ErrorMessage)
        }
    End Function

    Private Async Function SendAndWaitAsync(
        envelope As DaemonEnvelope,
        expectedMessageType As String,
        timeoutMs As Integer,
        cancellationToken As CancellationToken) As Task(Of DaemonEnvelope)

        Dim pipe As NamedPipeClientStream
        SyncLock _stateLock
            pipe = _activePipe
        End SyncLock
        If pipe Is Nothing OrElse Not pipe.IsConnected Then
            Return Nothing
        End If

        Dim reqId = envelope.RequestId
        Dim tcs As New TaskCompletionSource(Of DaemonEnvelope)(TaskCreationOptions.RunContinuationsAsynchronously)
        SyncLock _pendingLock
            _pendingRequests(reqId) = New PendingRequest With {
                .ExpectedMessageType = expectedMessageType,
                .Completion = tcs
            }
        End SyncLock

        Dim effectiveTimeout = Math.Max(200, timeoutMs)
        Try
            Using timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken)
                timeoutCts.CancelAfter(effectiveTimeout)
                Await WriteFrameRawAsync(pipe, envelope, timeoutCts.Token).ConfigureAwait(False)
                Dim delayTask = Task.Delay(effectiveTimeout, timeoutCts.Token)
                Dim winner = Await Task.WhenAny(tcs.Task, delayTask).ConfigureAwait(False)
                timeoutCts.Cancel()
                If winner Is tcs.Task Then
                    Return Await tcs.Task.ConfigureAwait(False)
                End If
                RemovePendingRequest(reqId)
                Return Nothing
            End Using
        Catch
            RemovePendingRequest(reqId)
            Return Nothing
        End Try
    End Function

    Private Async Function WriteFrameRawAsync(pipe As NamedPipeClientStream, envelope As DaemonEnvelope, ct As CancellationToken) As Task
        Dim frame = DaemonProtocol.SerializeFrame(envelope)
        Dim bytes = Utf8NoBom.GetBytes(frame)
        Dim acquired = False
        Try
            Await _writeGate.WaitAsync(ct).ConfigureAwait(False)
            acquired = True
            If pipe Is Nothing OrElse Not pipe.IsConnected Then
                Throw New IOException("Daemon pipe is not connected.")
            End If
            Await pipe.WriteAsync(bytes.AsMemory(0, bytes.Length), ct).ConfigureAwait(False)
            Await pipe.FlushAsync(ct).ConfigureAwait(False)
        Finally
            If acquired Then
                Try
                    _writeGate.Release()
                Catch
                End Try
            End If
        End Try
    End Function

    Private Async Function ReadNextEnvelopeAsync(reader As StreamReader, ct As CancellationToken) As Task(Of DaemonEnvelope)
        While Not ct.IsCancellationRequested
            Dim line As String
            Try
                line = Await reader.ReadLineAsync(ct).ConfigureAwait(False)
            Catch ex As OperationCanceledException
                Return Nothing
            Catch ex As IOException
                Return Nothing
            Catch ex As ObjectDisposedException
                Return Nothing
            End Try

            If line Is Nothing Then Return Nothing
            If String.IsNullOrWhiteSpace(line) Then Continue While

            Dim env As DaemonEnvelope = Nothing
            Dim err As String = ""
            If DaemonProtocol.TryDeserializeFrame(line, env, err) Then
                Return env
            End If
            RaiseClientError(New InvalidDataException("Invalid daemon frame: " & err))
        End While
        Return Nothing
    End Function

    ' ---- parsing & utility helpers ----

    Private Sub ParseWelcomeMetadata(welcomeEnv As DaemonEnvelope, ByRef welcomePid As Integer)
        welcomePid = 0
        If Not welcomeEnv.Payload.HasValue OrElse welcomeEnv.Payload.Value.ValueKind <> JsonValueKind.Object Then Return
        Dim pidOpt = TryGetJsonInt(welcomeEnv.Payload, "daemonPid")
        Dim ver = TryGetJsonString(welcomeEnv.Payload, "daemonVersion")
        Dim cId = TryGetJsonString(welcomeEnv.Payload, "clientId")
        Dim stayOpt = TryGetJsonBool(welcomeEnv.Payload, "stayAlive")
        Dim cntOpt = TryGetJsonInt(welcomeEnv.Payload, "clientCount")

        If pidOpt.HasValue AndAlso pidOpt.Value > 0 Then welcomePid = pidOpt.Value
        SyncLock _stateLock
            If pidOpt.HasValue AndAlso pidOpt.Value > 0 Then _daemonPid = pidOpt.Value
            If Not String.IsNullOrWhiteSpace(ver) Then _daemonVersion = ver
            If Not String.IsNullOrWhiteSpace(cId) Then _clientId = cId
            If stayOpt.HasValue Then _stayAlive = stayOpt.Value
            If cntOpt.HasValue Then _connectedClientCount = cntOpt.Value
        End SyncLock
    End Sub

    Private Shared Function ParseSnapshot(env As DaemonEnvelope) As DaemonStateSnapshot
        If env Is Nothing OrElse Not env.Payload.HasValue OrElse env.Payload.Value.ValueKind <> JsonValueKind.Object Then
            Return Nothing
        End If
        Try
            Return JsonSerializer.Deserialize(Of DaemonStateSnapshot)(env.Payload.Value.GetRawText(), PayloadJsonOptions)
        Catch
            Return Nothing
        End Try
    End Function

    Private Shared Function ParseDeltaEvent(env As DaemonEnvelope) As DaemonEvent
        If env Is Nothing Then Return Nothing
        If env.Payload.HasValue AndAlso env.Payload.Value.ValueKind = JsonValueKind.Object Then
            Try
                Dim evt = JsonSerializer.Deserialize(Of DaemonEvent)(env.Payload.Value.GetRawText(), PayloadJsonOptions)
                If evt IsNot Nothing Then
                    If evt.Seq <= 0L AndAlso env.Seq > 0L Then evt.Seq = env.Seq
                    Return evt
                End If
            Catch
            End Try
        End If
        Return New DaemonEvent With {
            .Seq = env.Seq,
            .Kind = DaemonMessageTypes.DeltaEvent,
            .TimestampUtc = env.TimestampUtc,
            .Payload = env.Payload
        }
    End Function

    Private Shared Sub ValidateVerbLane(verb As String, expectedLane As DaemonCommandLane)
        Dim actualLane As DaemonCommandLane
        If Not ActionQueue.TryClassifyLane(verb, actualLane) Then
            Throw New ArgumentException($"Unknown daemon action verb '{verb}'.", NameOf(verb))
        End If
        If actualLane <> expectedLane Then
            Throw New ArgumentException($"Verb '{verb}' belongs to lane {actualLane}, not {expectedLane}.", NameOf(verb))
        End If
    End Sub

    Private Function BuildActionRequest(
        verb As String,
        arguments As IEnumerable(Of String),
        targetRepoKey As String,
        Optional coalesceKey As String = "") As DaemonActionRequest

        Return New DaemonActionRequest With {
            .RequestId = NextRequestId("cmd"),
            .Verb = If(verb, "").Trim(),
            .Arguments = If(arguments IsNot Nothing, arguments.Where(Function(a) a IsNot Nothing).ToList(), New List(Of String)()),
            .TargetRepoKey = If(targetRepoKey, ""),
            .CoalesceKey = If(coalesceKey, ""),
            .ClientId = ClientId
        }
    End Function

    Private Shared Function BuildDisconnectedActionResult(
        request As DaemonActionRequest,
        lane As DaemonCommandLane,
        message As String) As DaemonActionResult

        Return New DaemonActionResult With {
            .RequestId = If(request IsNot Nothing, request.RequestId, ""),
            .Verb = If(request IsNot Nothing, request.Verb, ""),
            .Lane = lane,
            .Ok = False,
            .ExitCode = -1,
            .ErrorOutput = message,
            .Message = message
        }
    End Function

    Private Sub RemovePendingRequest(reqId As String)
        SyncLock _pendingLock
            _pendingRequests.Remove(reqId)
        End SyncLock
    End Sub

    Private Sub FailPendingRequests(reason As String)
        Dim toFail As List(Of PendingRequest)
        SyncLock _pendingLock
            toFail = _pendingRequests.Values.ToList()
            _pendingRequests.Clear()
        End SyncLock

        For Each p In toFail
            Dim errEnv = DaemonProtocol.CreateErrorEnvelope("", reason)
            p.Completion.TrySetResult(errEnv)
        Next
    End Sub

    Private Function NextRequestId(prefix As String) As String
        Dim n = Interlocked.Increment(_reqCounter)
        Return prefix & "-" & n.ToString(CultureInfo.InvariantCulture)
    End Function

    Private Function NextBackoffDelayMs(attempt As Integer) As Integer
        Dim u As Double
        SyncLock _stateLock
            u = _random.NextDouble()
        End SyncLock
        Return ComputeBackoffDelayMs(
            attempt,
            _options.InitialBackoffMs,
            _options.MaxBackoffMs,
            _options.BackoffMultiplier,
            _options.JitterFraction,
            u)
    End Function

    Private Sub TransitionHealth(newState As DaemonHealthState, detail As String)
        Dim args As DaemonHealthChangedEventArgs = Nothing
        SyncLock _stateLock
            Dim prev = _healthState
            Dim normalizedDetail = If(detail, "")
            If prev = newState AndAlso String.Equals(_healthDetail, normalizedDetail, StringComparison.Ordinal) Then
                Return
            End If
            _healthState = newState
            _healthDetail = normalizedDetail
            args = New DaemonHealthChangedEventArgs(prev, newState, normalizedDetail, DateTime.UtcNow, _reconnectAttempt, _daemonPid)
        End SyncLock

        Try
            RaiseEvent HealthChanged(Me, args)
        Catch
        End Try
    End Sub

    Private Sub SignalConnected()
        Dim tcs As TaskCompletionSource(Of Boolean)
        SyncLock _stateLock
            tcs = _connectedSignal
        End SyncLock
        tcs.TrySetResult(True)
    End Sub

    Private Sub ResetConnectedSignal()
        SyncLock _stateLock
            If _connectedSignal.Task.IsCompleted Then
                _connectedSignal = New TaskCompletionSource(Of Boolean)(TaskCreationOptions.RunContinuationsAsynchronously)
            End If
        End SyncLock
    End Sub

    Private Sub RaiseSnapshotReceived(snap As DaemonStateSnapshot, isResync As Boolean, reason As String, receivedUtc As DateTime)
        Try
            RaiseEvent SnapshotReceived(Me, New DaemonSnapshotEventArgs(snap, isResync, reason, receivedUtc))
        Catch
        End Try
    End Sub

    Private Sub RaiseDeltaReceived(evt As DaemonEvent, receivedUtc As DateTime)
        Try
            RaiseEvent DeltaReceived(Me, New DaemonDeltaEventArgs(evt, receivedUtc))
        Catch
        End Try
    End Sub

    Private Sub RaiseClientError(ex As Exception)
        If ex Is Nothing Then Return
        Try
            RaiseEvent ClientError(Me, ex)
        Catch
        End Try
    End Sub

    Private Shared Function TryGetJsonString(payload As JsonElement?, propertyName As String) As String
        If Not payload.HasValue OrElse payload.Value.ValueKind <> JsonValueKind.Object Then Return ""
        Dim el As JsonElement
        If payload.Value.TryGetProperty(propertyName, el) AndAlso el.ValueKind = JsonValueKind.String Then
            Return If(el.GetString(), "")
        End If
        Return ""
    End Function

    Private Shared Function TryGetJsonInt(payload As JsonElement?, propertyName As String) As Integer?
        If Not payload.HasValue OrElse payload.Value.ValueKind <> JsonValueKind.Object Then Return Nothing
        Dim el As JsonElement
        If payload.Value.TryGetProperty(propertyName, el) AndAlso el.ValueKind = JsonValueKind.Number Then
            Dim v As Integer
            If el.TryGetInt32(v) Then Return v
        End If
        Return Nothing
    End Function

    Private Shared Function TryGetJsonBool(payload As JsonElement?, propertyName As String) As Boolean?
        If Not payload.HasValue OrElse payload.Value.ValueKind <> JsonValueKind.Object Then Return Nothing
        Dim el As JsonElement
        If payload.Value.TryGetProperty(propertyName, el) Then
            If el.ValueKind = JsonValueKind.True Then Return True
            If el.ValueKind = JsonValueKind.False Then Return False
        End If
        Return Nothing
    End Function

    Private Shared Sub DisposePipeQuietly(pipe As NamedPipeClientStream)
        If pipe Is Nothing Then Return
        Try
            pipe.Dispose()
        Catch
        End Try
    End Sub

    Private Shared Sub DisposeReaderQuietly(reader As StreamReader)
        If reader Is Nothing Then Return
        Try
            reader.Dispose()
        Catch
        End Try
    End Sub
End Class
