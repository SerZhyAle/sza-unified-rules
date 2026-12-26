Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.IO.Pipes
Imports System.Linq
Imports System.Threading
Imports System.Threading.Channels

''' <summary>
''' Concurrent local Named Pipe server for the PQShell control daemon.
''' Speaks versioned NDJSON frames via DaemonProtocol over current-user SID PipeSecurity ACLs,
''' replays EventRingBuffer deltas with sinceSeq and gap-to-snapshot resync, and dispatches
''' ActionQueue commands off the client read loop so Urgent controls never block behind slow reads.
''' </summary>
Public NotInheritable Class DaemonPipeServer
    Implements IDisposable

    Private NotInheritable Class PipeClientSession
        Implements IDisposable

        Public ReadOnly Property ClientId As String
        Public ReadOnly Property Pipe As NamedPipeServerStream
        Public ReadOnly Property WriteGate As New SemaphoreSlim(1, 1)
        Public Property Subscribed As Boolean = False
        Public Property LastSentSeq As Long = 0L

        Private ReadOnly _deltaChannel As Channel(Of (Seq As Long, Envelope As DaemonEnvelope))
        Private ReadOnly _writerCts As New CancellationTokenSource()
        Private _writerTask As Task = Nothing
        Private _disposed As Integer = 0

        Public Sub New(clientId As String, pipe As NamedPipeServerStream)
            Me.ClientId = clientId
            Me.Pipe = pipe
            _deltaChannel = Channel.CreateUnbounded(Of (Seq As Long, Envelope As DaemonEnvelope))(New UnboundedChannelOptions With {
                .SingleReader = True,
                .SingleWriter = False,
                .AllowSynchronousContinuations = False
            })
        End Sub

        Public ReadOnly Property IsDisposed As Boolean
            Get
                Return Volatile.Read(_disposed) <> 0
            End Get
        End Property

        Public ReadOnly Property CancellationToken As CancellationToken
            Get
                Return _writerCts.Token
            End Get
        End Property

        Public Sub StartDeltaWriter(sendFunc As Func(Of PipeClientSession, DaemonEnvelope, CancellationToken, Task(Of Boolean)), updateSeqFunc As Action(Of PipeClientSession, Long))
            If _writerTask IsNot Nothing OrElse IsDisposed Then Return
            _writerTask = Task.Run(Async Function() As Task
                                       Try
                                           Dim reader = _deltaChannel.Reader
                                           While Await reader.WaitToReadAsync(_writerCts.Token).ConfigureAwait(False)
                                               Dim item As (Seq As Long, Envelope As DaemonEnvelope) = Nothing
                                               While reader.TryRead(item)
                                                   If IsDisposed OrElse _writerCts.IsCancellationRequested Then Exit While
                                                   Dim sent = Await sendFunc(Me, item.Envelope, _writerCts.Token).ConfigureAwait(False)
                                                   If sent Then updateSeqFunc(Me, item.Seq)
                                               End While
                                           End While
                                       Catch ex As OperationCanceledException
                                       Catch ex As ObjectDisposedException
                                       Catch
                                       End Try
                                   End Function)
        End Sub

        Public Sub EnqueueDelta(seqValue As Long, envelope As DaemonEnvelope)
            If IsDisposed OrElse envelope Is Nothing Then Return
            _deltaChannel.Writer.TryWrite((seqValue, envelope))
        End Sub

        Public Sub Dispose() Implements IDisposable.Dispose
            If Interlocked.Exchange(_disposed, 1) <> 0 Then Return
            Try
                _deltaChannel.Writer.TryComplete()
            Catch
            End Try
            Try
                _writerCts.Cancel()
            Catch
            End Try
            Try
                Pipe.Dispose()
            Catch
            End Try
            Try
                WriteGate.Dispose()
            Catch
            End Try
            Try
                _writerCts.Dispose()
            Catch
            End Try
        End Sub
    End Class

    Private Shared ReadOnly Utf8NoBom As New UTF8Encoding(False)
    Private Shared ReadOnly FrameJsonOptions As New JsonSerializerOptions With {
        .PropertyNameCaseInsensitive = True
    }

    Private ReadOnly _pipeName As String
    Private ReadOnly _cache As DaemonStateCache
    Private ReadOnly _actionQueue As ActionQueue
    Private ReadOnly _daemonVersion As String
    Private ReadOnly _portfolioRoot As String
    Private ReadOnly _stayAliveProvider As Func(Of Boolean)
    Private ReadOnly _stayAliveSetter As Action(Of Boolean)
    Private ReadOnly _healthProvider As Func(Of DaemonHealthState)
    Private ReadOnly _inboxWatcherStateProvider As Func(Of String)

    Private ReadOnly _lifecycleLock As New Object()
    Private ReadOnly _clientsLock As New Object()
    Private ReadOnly _clients As New Dictionary(Of String, PipeClientSession)(StringComparer.Ordinal)

    Private _cts As CancellationTokenSource = Nothing
    Private _acceptTask As Task = Nothing
    Private _running As Boolean = False
    Private _disposed As Boolean = False
    Private _deltaSubscribed As Boolean = False
    Private _nextClientNumber As Long = 0L

    Public Event ClientCountChanged(sender As Object, clientCount As Integer)
    Public Event ServerError(sender As Object, ex As Exception)

    Public Sub New(
        pipeName As String,
        cache As DaemonStateCache,
        actionQueue As ActionQueue,
        Optional daemonVersion As String = "",
        Optional portfolioRoot As String = "",
        Optional stayAliveProvider As Func(Of Boolean) = Nothing,
        Optional stayAliveSetter As Action(Of Boolean) = Nothing,
        Optional healthProvider As Func(Of DaemonHealthState) = Nothing,
        Optional inboxWatcherStateProvider As Func(Of String) = Nothing)

        If Not DaemonProtocol.IsValidPipeName(pipeName) Then
            Throw New ArgumentException("Invalid daemon pipe name.", NameOf(pipeName))
        End If
        If cache Is Nothing Then
            Throw New ArgumentNullException(NameOf(cache))
        End If
        If actionQueue Is Nothing Then
            Throw New ArgumentNullException(NameOf(actionQueue))
        End If

        _pipeName = pipeName
        _cache = cache
        _actionQueue = actionQueue
        _daemonVersion = If(daemonVersion, "")
        _portfolioRoot = If(String.IsNullOrWhiteSpace(portfolioRoot), cache.PortfolioRoot, portfolioRoot)
        _stayAliveProvider = stayAliveProvider
        _stayAliveSetter = stayAliveSetter
        _healthProvider = healthProvider
        _inboxWatcherStateProvider = inboxWatcherStateProvider
    End Sub

    Public ReadOnly Property PipeName As String
        Get
            Return _pipeName
        End Get
    End Property

    Public ReadOnly Property IsRunning As Boolean
        Get
            SyncLock _lifecycleLock
                Return _running AndAlso Not _disposed
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property ConnectedClientCount As Integer
        Get
            SyncLock _clientsLock
                Return _clients.Count
            End SyncLock
        End Get
    End Property

    Public Sub Start()
        Dim ctsToUse As CancellationTokenSource
        SyncLock _lifecycleLock
            If _disposed Then Throw New ObjectDisposedException(NameOf(DaemonPipeServer))
            If _running Then Return
            _running = True
            _cts = New CancellationTokenSource()
            ctsToUse = _cts
            If Not _deltaSubscribed Then
                AddHandler _cache.DeltaEmitted, AddressOf OnCacheDeltaEmitted
                _deltaSubscribed = True
            End If
            _acceptTask = Task.Run(Function() AcceptLoopAsync(ctsToUse.Token))
        End SyncLock
    End Sub

    Public Async Function StopAsync() As Task
        Dim ctsToCancel As CancellationTokenSource = Nothing
        Dim acceptToWait As Task = Nothing
        Dim unsubDelta = False

        SyncLock _lifecycleLock
            If Not _running AndAlso _cts Is Nothing Then Return
            _running = False
            ctsToCancel = _cts
            _cts = Nothing
            acceptToWait = _acceptTask
            _acceptTask = Nothing
            If _deltaSubscribed Then
                _deltaSubscribed = False
                unsubDelta = True
            End If
        End SyncLock

        If unsubDelta Then
            RemoveHandler _cache.DeltaEmitted, AddressOf OnCacheDeltaEmitted
        End If

        If ctsToCancel IsNot Nothing Then
            Try
                ctsToCancel.Cancel()
            Catch
            End Try
        End If

        Dim sessionsToClose As List(Of PipeClientSession)
        SyncLock _clientsLock
            sessionsToClose = _clients.Values.ToList()
            _clients.Clear()
        End SyncLock

        For Each session In sessionsToClose
            session.Dispose()
        Next
        If sessionsToClose.Count > 0 Then
            RaiseClientCountChanged(0)
        End If

        If acceptToWait IsNot Nothing Then
            Try
                Dim delayTask = Task.Delay(TimeSpan.FromSeconds(2))
                Await Task.WhenAny(acceptToWait, delayTask).ConfigureAwait(False)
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
        SyncLock _lifecycleLock
            If _disposed Then Return
            _disposed = True
        End SyncLock
        Try
            StopAsync().GetAwaiter().GetResult()
        Catch
        End Try
    End Sub

    ' ---- accept loop & per-client session handling ----

    Private Async Function AcceptLoopAsync(ct As CancellationToken) As Task
        While Not ct.IsCancellationRequested
            Dim pipe As NamedPipeServerStream = Nothing
            Dim retryAfterError = False
            Try
                pipe = DaemonProtocol.CreateServerPipe(_pipeName)
                Await pipe.WaitForConnectionAsync(ct).ConfigureAwait(False)
            Catch ex As OperationCanceledException
                If pipe IsNot Nothing Then pipe.Dispose()
                Exit While
            Catch ex As ObjectDisposedException
                If pipe IsNot Nothing Then pipe.Dispose()
                Exit While
            Catch ex As Exception
                If pipe IsNot Nothing Then pipe.Dispose()
                RaiseServerError(ex)
                If ct.IsCancellationRequested Then Exit While
                retryAfterError = True
            End Try

            If retryAfterError Then
                Try
                    Await Task.Delay(50, ct).ConfigureAwait(False)
                Catch cancelEx As OperationCanceledException
                    Exit While
                End Try
                Continue While
            End If

            If ct.IsCancellationRequested Then
                pipe.Dispose()
                Exit While
            End If

            Dim clientNum = Interlocked.Increment(_nextClientNumber)
            Dim clientId = "client-" & clientNum.ToString(CultureInfo.InvariantCulture)
            Dim session As New PipeClientSession(clientId, pipe)
            session.StartDeltaWriter(AddressOf SendEnvelopeAsync, AddressOf UpdateLastSentSeq)
            Dim newCount As Integer
            SyncLock _clientsLock
                _clients(clientId) = session
                newCount = _clients.Count
            End SyncLock
            RaiseClientCountChanged(newCount)

            Dim ignored = Task.Run(Function() HandleClientAsync(session, ct))
        End While
    End Function

    Private Async Function HandleClientAsync(session As PipeClientSession, serverCt As CancellationToken) As Task
        Try
            Using reader As New StreamReader(session.Pipe, Utf8NoBom, detectEncodingFromByteOrderMarks:=False, bufferSize:=8192, leaveOpen:=True)
                While Not serverCt.IsCancellationRequested AndAlso Not session.IsDisposed AndAlso session.Pipe.IsConnected
                    Dim line As String
                    Try
                        line = Await reader.ReadLineAsync(serverCt).ConfigureAwait(False)
                    Catch ex As OperationCanceledException
                        Exit While
                    Catch ex As IOException
                        Exit While
                    Catch ex As ObjectDisposedException
                        Exit While
                    End Try

                    If line Is Nothing Then Exit While
                    If String.IsNullOrWhiteSpace(line) Then Continue While

                    Dim envelope As DaemonEnvelope = Nothing
                    Dim errorReason As String = ""
                    If Not DaemonProtocol.TryDeserializeFrame(line, envelope, errorReason) Then
                        Dim errEnv = DaemonProtocol.CreateErrorEnvelope("", errorReason)
                        Await SendEnvelopeAsync(session, errEnv, serverCt).ConfigureAwait(False)
                        Continue While
                    End If

                    Await HandleEnvelopeAsync(session, envelope, serverCt).ConfigureAwait(False)
                End While
            End Using
        Catch ex As Exception
            RaiseServerError(ex)
        Finally
            RemoveAndDisposeClient(session)
        End Try
    End Function

    Private Async Function HandleEnvelopeAsync(
        session As PipeClientSession,
        envelope As DaemonEnvelope,
        ct As CancellationToken) As Task

        Dim msgType = If(envelope.MessageType, "").Trim()
        Select Case msgType
            Case DaemonMessageTypes.Hello
                Dim welcome = DaemonProtocol.CreateRequest(
                    DaemonMessageTypes.Welcome,
                    envelope.RequestId,
                    New With {
                        .protocolVersion = DaemonProtocol.ProtocolVersion,
                        .daemonPid = Environment.ProcessId,
                        .daemonVersion = _daemonVersion,
                        .portfolioRoot = _portfolioRoot,
                        .pipeName = _pipeName,
                        .latestSeq = _cache.RingBuffer.LatestSeq,
                        .oldestSeq = _cache.RingBuffer.OldestSeq,
                        .stayAlive = GetStayAliveSafe(),
                        .health = GetHealthSafe().ToString(),
                        .inboxWatcher = GetInboxWatcherStateSafe(),
                        .clientCount = ConnectedClientCount,
                        .clientId = session.ClientId
                    })
                Await SendEnvelopeAsync(session, welcome, ct).ConfigureAwait(False)

            Case DaemonMessageTypes.Ping
                Dim pong = DaemonProtocol.CreateRequest(
                    DaemonMessageTypes.Pong,
                    envelope.RequestId,
                    New With {
                        .daemonPid = Environment.ProcessId,
                        .health = GetHealthSafe().ToString(),
                        .stayAlive = GetStayAliveSafe(),
                        .inboxWatcher = GetInboxWatcherStateSafe(),
                        .clientCount = ConnectedClientCount
                    })
                Await SendEnvelopeAsync(session, pong, ct).ConfigureAwait(False)

            Case DaemonMessageTypes.Subscribe
                Await HandleSubscribeAsync(session, envelope, ct).ConfigureAwait(False)

            Case DaemonMessageTypes.SnapshotRequest
                Await HandleSnapshotRequestAsync(session, envelope, ct).ConfigureAwait(False)

            Case DaemonMessageTypes.CommandRequest
                Dim req = ParseActionRequest(envelope)
                If req Is Nothing OrElse String.IsNullOrWhiteSpace(req.Verb) Then
                    Dim badReq = DaemonProtocol.CreateErrorEnvelope(envelope.RequestId, "Command request payload must specify a verb.")
                    Await SendEnvelopeAsync(session, badReq, ct).ConfigureAwait(False)
                    Return
                End If
                ' Dispatch off the client read loop so Urgent commands never wait behind slow Read/Probe requests on the same pipe.
                Dim ignored = Task.Run(Function() ExecuteCommandForClientAsync(session, envelope.RequestId, req, ct))

            Case DaemonMessageTypes.SetStayAlive
                Await HandleSetStayAliveAsync(session, envelope, ct).ConfigureAwait(False)

            Case Else
                Dim errEnv = DaemonProtocol.CreateErrorEnvelope(envelope.RequestId, "Unsupported message type '" & msgType & "'.")
                Await SendEnvelopeAsync(session, errEnv, ct).ConfigureAwait(False)
        End Select
    End Function

    Private Async Function HandleSubscribeAsync(
        session As PipeClientSession,
        envelope As DaemonEnvelope,
        ct As CancellationToken) As Task

        Dim hasSinceSeq = False
        Dim sinceSeq As Long = 0L
        Dim autoSnapshot = False

        If envelope.Payload.HasValue AndAlso envelope.Payload.Value.ValueKind = JsonValueKind.Object Then
            Dim p = envelope.Payload.Value
            Dim seqEl As JsonElement
            If p.TryGetProperty("sinceSeq", seqEl) AndAlso seqEl.ValueKind = JsonValueKind.Number AndAlso seqEl.TryGetInt64(sinceSeq) Then
                hasSinceSeq = True
            End If
            Dim snapEl As JsonElement
            If p.TryGetProperty("autoSnapshot", snapEl) AndAlso (snapEl.ValueKind = JsonValueKind.True OrElse snapEl.ValueKind = JsonValueKind.False) Then
                autoSnapshot = snapEl.GetBoolean()
            End If
        End If

        If hasSinceSeq Then
            Dim replay = _cache.RingBuffer.GetSince(sinceSeq)
            If replay.RequiresSnapshot Then
                SyncLock _clientsLock
                    session.Subscribed = True
                End SyncLock

                Dim resync = DaemonProtocol.CreateRequest(
                    DaemonMessageTypes.ResyncRequired,
                    envelope.RequestId,
                    New With {
                        .requestedSinceSeq = replay.RequestedSinceSeq,
                        .oldestSeq = replay.OldestRetainedSeq,
                        .latestSeq = replay.LatestSeq,
                        .reason = replay.GapReason
                    })
                Await SendEnvelopeAsync(session, resync, ct).ConfigureAwait(False)

                If autoSnapshot Then
                    Await SendSnapshotEnvelopeAsync(session, envelope.RequestId, ct).ConfigureAwait(False)
                End If
                Return
            End If

            SyncLock _clientsLock
                session.Subscribed = True
            End SyncLock

            For Each evt In replay.Events
                If evt Is Nothing Then Continue For
                Dim evtEnv = DaemonProtocol.CreateEventEnvelope(evt)
                Dim sent = Await SendEnvelopeAsync(session, evtEnv, ct).ConfigureAwait(False)
                If Not sent Then Return
                UpdateLastSentSeq(session, evt.Seq)
            Next

            Dim ack = DaemonProtocol.CreateRequest(
                DaemonMessageTypes.Subscribe,
                envelope.RequestId,
                New With {
                    .subscribed = True,
                    .replayedCount = replay.Events.Count,
                    .latestSeq = replay.LatestSeq,
                    .requiresSnapshot = False
                })
            Await SendEnvelopeAsync(session, ack, ct).ConfigureAwait(False)
            Return
        End If

        Dim headSeq = _cache.LastSeq
        SyncLock _clientsLock
            session.Subscribed = True
            If headSeq > session.LastSentSeq Then session.LastSentSeq = headSeq
        End SyncLock

        Dim simpleAck = DaemonProtocol.CreateRequest(
            DaemonMessageTypes.Subscribe,
            envelope.RequestId,
            New With {
                .subscribed = True,
                .replayedCount = 0,
                .latestSeq = headSeq,
                .requiresSnapshot = False
            })
        Await SendEnvelopeAsync(session, simpleAck, ct).ConfigureAwait(False)
    End Function

    Private Async Function HandleSnapshotRequestAsync(
        session As PipeClientSession,
        envelope As DaemonEnvelope,
        ct As CancellationToken) As Task

        Dim refreshFirst = False
        If envelope.Payload.HasValue AndAlso envelope.Payload.Value.ValueKind = JsonValueKind.Object Then
            Dim refreshEl As JsonElement
            If envelope.Payload.Value.TryGetProperty("refresh", refreshEl) AndAlso refreshEl.ValueKind = JsonValueKind.True Then
                refreshFirst = True
            End If
        End If

        If refreshFirst Then
            _cache.RefreshAll(emitSummaryEvent:=False)
        End If

        Await SendSnapshotEnvelopeAsync(session, envelope.RequestId, ct).ConfigureAwait(False)
    End Function

    Private Async Function SendSnapshotEnvelopeAsync(
        session As PipeClientSession,
        requestId As String,
        ct As CancellationToken) As Task

        Dim snap = _cache.GetSnapshot()
        Dim env As New DaemonEnvelope With {
            .Version = DaemonProtocol.ProtocolVersion,
            .MessageType = DaemonMessageTypes.Snapshot,
            .RequestId = If(requestId, ""),
            .Seq = snap.Seq,
            .TimestampUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture),
            .Ok = True,
            .Payload = DaemonProtocol.ToJsonElement(snap)
        }
        Dim sent = Await SendEnvelopeAsync(session, env, ct).ConfigureAwait(False)
        If sent Then UpdateLastSentSeq(session, snap.Seq)
    End Function

    Private Async Function ExecuteCommandForClientAsync(
        session As PipeClientSession,
        requestId As String,
        actionRequest As DaemonActionRequest,
        ct As CancellationToken) As Task

        Dim errEnv As DaemonEnvelope = Nothing
        Try
            Dim result = Await _actionQueue.EnqueueAsync(actionRequest, ct).ConfigureAwait(False)
            Dim response As New DaemonEnvelope With {
                .Version = DaemonProtocol.ProtocolVersion,
                .MessageType = DaemonMessageTypes.CommandResponse,
                .RequestId = If(requestId, ""),
                .Seq = _cache.LastSeq,
                .TimestampUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture),
                .Ok = result.Ok,
                .ErrorMessage = If(result.Ok, "", If(String.IsNullOrWhiteSpace(result.ErrorOutput), result.Message, result.ErrorOutput)),
                .Payload = DaemonProtocol.ToJsonElement(result)
            }
            Dim frame = DaemonProtocol.SerializeFrame(response)
            Await SendSerializedFrameAsync(session, frame, ct).ConfigureAwait(False)
        Catch ex As Exception
            errEnv = DaemonProtocol.CreateErrorEnvelope(requestId, ex.Message)
        End Try
        If errEnv IsNot Nothing Then
            Await SendEnvelopeAsync(session, errEnv, ct).ConfigureAwait(False)
        End If
    End Function

    Private Async Function HandleSetStayAliveAsync(
        session As PipeClientSession,
        envelope As DaemonEnvelope,
        ct As CancellationToken) As Task

        Dim enabled = GetStayAliveSafe()
        Dim parsed = False
        If envelope.Payload.HasValue AndAlso envelope.Payload.Value.ValueKind = JsonValueKind.Object Then
            Dim p = envelope.Payload.Value
            Dim flagEl As JsonElement
            If p.TryGetProperty("stayAlive", flagEl) AndAlso (flagEl.ValueKind = JsonValueKind.True OrElse flagEl.ValueKind = JsonValueKind.False) Then
                enabled = flagEl.GetBoolean()
                parsed = True
            ElseIf p.TryGetProperty("enabled", flagEl) AndAlso (flagEl.ValueKind = JsonValueKind.True OrElse flagEl.ValueKind = JsonValueKind.False) Then
                enabled = flagEl.GetBoolean()
                parsed = True
            End If
        End If

        If Not parsed Then
            Dim bad = DaemonProtocol.CreateErrorEnvelope(envelope.RequestId, "daemon.stayAlive payload requires boolean 'stayAlive' or 'enabled'.")
            Await SendEnvelopeAsync(session, bad, ct).ConfigureAwait(False)
            Return
        End If

        If _stayAliveSetter IsNot Nothing Then
            _stayAliveSetter(enabled)
        End If

        Dim reply = DaemonProtocol.CreateRequest(
            DaemonMessageTypes.SetStayAlive,
            envelope.RequestId,
            New With {
                .stayAlive = enabled,
                .clientCount = ConnectedClientCount
            })
        Await SendEnvelopeAsync(session, reply, ct).ConfigureAwait(False)
        Await BroadcastHealthAsync(GetHealthSafe(), If(enabled, "stay-alive-enabled", "stay-alive-disabled")).ConfigureAwait(False)
    End Function

    ' ---- broadcasts ----

    Private Sub OnCacheDeltaEmitted(sender As Object, evt As DaemonEvent)
        If evt Is Nothing Then Return
        Dim envelope = DaemonProtocol.CreateEventEnvelope(evt)
        Dim targets As List(Of PipeClientSession)
        SyncLock _clientsLock
            targets = _clients.Values.Where(Function(c) c.Subscribed AndAlso evt.Seq > c.LastSentSeq AndAlso Not c.IsDisposed).ToList()
        End SyncLock

        ' Enqueue onto each session's single-reader FIFO channel so burst deltas arrive strictly in evt.Seq order.
        For Each session In targets
            session.EnqueueDelta(evt.Seq, envelope)
        Next
    End Sub

    Public Function BroadcastHealthAsync(health As DaemonHealthState, Optional detail As String = "") As Task
        Dim env = DaemonProtocol.CreateRequest(
            DaemonMessageTypes.HealthChanged,
            "",
            New With {
                .health = health.ToString(),
                .detail = If(detail, ""),
                .stayAlive = GetStayAliveSafe(),
                .clientCount = ConnectedClientCount,
                .daemonPid = Environment.ProcessId
            })
        Return BroadcastEnvelopeAsync(env, subscribedOnly:=False)
    End Function

    Public Function BroadcastUpdatingAsync(reason As String, Optional changedPaths As IReadOnlyList(Of String) = Nothing) As Task
        Dim pathsList = If(changedPaths IsNot Nothing, changedPaths.ToArray(), Array.Empty(Of String)())
        Dim env = DaemonProtocol.CreateRequest(
            DaemonMessageTypes.DaemonUpdating,
            "",
            New With {
                .health = DaemonHealthState.Updating.ToString(),
                .reason = If(reason, ""),
                .changedPaths = pathsList,
                .daemonPid = Environment.ProcessId
            })
        Return BroadcastEnvelopeAsync(env, subscribedOnly:=False)
    End Function

    Public Function BroadcastShutdownAsync(reason As String) As Task
        Dim env = DaemonProtocol.CreateRequest(
            DaemonMessageTypes.DaemonShutdown,
            "",
            New With {
                .reason = If(reason, ""),
                .daemonPid = Environment.ProcessId
            })
        Return BroadcastEnvelopeAsync(env, subscribedOnly:=False)
    End Function

    Private Async Function BroadcastEnvelopeAsync(envelope As DaemonEnvelope, subscribedOnly As Boolean) As Task
        Dim targets As List(Of PipeClientSession)
        SyncLock _clientsLock
            targets = _clients.Values.Where(Function(c) Not c.IsDisposed AndAlso (Not subscribedOnly OrElse c.Subscribed)).ToList()
        End SyncLock
        If targets.Count = 0 Then Return

        Dim tasks = targets.Select(Function(s) SendEnvelopeAsync(s, envelope, CancellationToken.None)).ToArray()
        Try
            Await Task.WhenAll(tasks).ConfigureAwait(False)
        Catch
        End Try
    End Function

    ' ---- low-level frame write & helpers ----

    Private Async Function SendEnvelopeAsync(
        session As PipeClientSession,
        envelope As DaemonEnvelope,
        ct As CancellationToken) As Task(Of Boolean)

        If session Is Nothing OrElse session.IsDisposed Then Return False

        Dim frame As String
        Try
            frame = DaemonProtocol.SerializeFrame(envelope)
        Catch ex As Exception
            RaiseServerError(ex)
            Return False
        End Try

        Return Await SendSerializedFrameAsync(session, frame, ct).ConfigureAwait(False)
    End Function

    Private Async Function SendSerializedFrameAsync(
        session As PipeClientSession,
        frame As String,
        ct As CancellationToken) As Task(Of Boolean)

        If session Is Nothing OrElse session.IsDisposed Then Return False

        Dim frameBytes As Byte()
        Try
            frameBytes = Utf8NoBom.GetBytes(frame)
        Catch ex As Exception
            RaiseServerError(ex)
            Return False
        End Try

        Dim acquired = False
        Try
            Await session.WriteGate.WaitAsync(ct).ConfigureAwait(False)
            acquired = True
            If session.IsDisposed OrElse Not session.Pipe.IsConnected Then Return False
            Await session.Pipe.WriteAsync(frameBytes.AsMemory(0, frameBytes.Length), ct).ConfigureAwait(False)
            Await session.Pipe.FlushAsync(ct).ConfigureAwait(False)
            Return True
        Catch ex As IOException
            Return False
        Catch ex As ObjectDisposedException
            Return False
        Catch ex As OperationCanceledException
            Return False
        Catch ex As Exception
            RaiseServerError(ex)
            Return False
        Finally
            If acquired AndAlso Not session.IsDisposed Then
                Try
                    session.WriteGate.Release()
                Catch
                End Try
            End If
        End Try
    End Function

    Private Sub RemoveAndDisposeClient(session As PipeClientSession)
        Dim removed = False
        Dim remaining = 0
        SyncLock _clientsLock
            removed = _clients.Remove(session.ClientId)
            remaining = _clients.Count
        End SyncLock
        session.Dispose()
        If removed Then
            RaiseClientCountChanged(remaining)
        End If
    End Sub

    Private Sub UpdateLastSentSeq(session As PipeClientSession, seqValue As Long)
        SyncLock _clientsLock
            If seqValue > session.LastSentSeq Then session.LastSentSeq = seqValue
        End SyncLock
    End Sub

    Private Shared Function ParseActionRequest(envelope As DaemonEnvelope) As DaemonActionRequest
        If Not envelope.Payload.HasValue OrElse envelope.Payload.Value.ValueKind <> JsonValueKind.Object Then
            Return Nothing
        End If
        Try
            Dim req = JsonSerializer.Deserialize(Of DaemonActionRequest)(envelope.Payload.Value.GetRawText(), FrameJsonOptions)
            If req Is Nothing Then Return Nothing
            If String.IsNullOrWhiteSpace(req.RequestId) Then req.RequestId = If(envelope.RequestId, "")
            Return req
        Catch
            Return Nothing
        End Try
    End Function

    Private Function GetStayAliveSafe() As Boolean
        If _stayAliveProvider Is Nothing Then Return False
        Try
            Return _stayAliveProvider()
        Catch
            Return False
        End Try
    End Function

    Private Function GetInboxWatcherStateSafe() As String
        If _inboxWatcherStateProvider Is Nothing Then Return ""
        Try
            Return If(_inboxWatcherStateProvider(), "")
        Catch
            Return ""
        End Try
    End Function

    Private Function GetHealthSafe() As DaemonHealthState
        If _healthProvider Is Nothing Then Return DaemonHealthState.Connected
        Try
            Return _healthProvider()
        Catch
            Return DaemonHealthState.Connected
        End Try
    End Function

    Private Sub RaiseClientCountChanged(count As Integer)
        Try
            RaiseEvent ClientCountChanged(Me, count)
        Catch
        End Try
    End Sub

    Private Sub RaiseServerError(ex As Exception)
        If ex Is Nothing Then Return
        Try
            RaiseEvent ServerError(Me, ex)
        Catch
        End Try
    End Sub
End Class
