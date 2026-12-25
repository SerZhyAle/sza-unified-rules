Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Text.Json.Serialization

Public NotInheritable Class DaemonEvent
    <JsonPropertyName("seq")>
    Public Property Seq As Long

    <JsonPropertyName("kind")>
    Public Property Kind As String = ""

    <JsonPropertyName("scope")>
    Public Property Scope As String = ""

    <JsonPropertyName("ts")>
    Public Property TimestampUtc As String = ""

    <JsonPropertyName("payload")>
    Public Property Payload As JsonElement?
End Class

Public NotInheritable Class EventReplayResult
    Public ReadOnly Property RequestedSinceSeq As Long
    Public ReadOnly Property LatestSeq As Long
    Public ReadOnly Property OldestRetainedSeq As Long
    Public ReadOnly Property RequiresSnapshot As Boolean
    Public ReadOnly Property GapReason As String
    Public ReadOnly Property Events As IReadOnlyList(Of DaemonEvent)

    Public Sub New(
        requestedSinceSeq As Long,
        latestSeq As Long,
        oldestRetainedSeq As Long,
        requiresSnapshot As Boolean,
        gapReason As String,
        events As IReadOnlyList(Of DaemonEvent))

        Me.RequestedSinceSeq = requestedSinceSeq
        Me.LatestSeq = latestSeq
        Me.OldestRetainedSeq = oldestRetainedSeq
        Me.RequiresSnapshot = requiresSnapshot
        Me.GapReason = If(gapReason, "")
        Me.Events = If(events, Array.Empty(Of DaemonEvent)())
    End Sub
End Class

Public NotInheritable Class EventRingBuffer
    Public Const DefaultCapacity As Integer = DaemonProtocol.DefaultEventBufferCapacity

    Private ReadOnly _syncRoot As New Object()
    Private ReadOnly _slots() As DaemonEvent
    Private ReadOnly _capacity As Integer
    Private _head As Integer = 0
    Private _count As Integer = 0
    Private _latestSeq As Long = 0

    Public Sub New(Optional capacity As Integer = DefaultCapacity)
        If capacity <= 0 Then
            Throw New ArgumentOutOfRangeException(NameOf(capacity), capacity, "Ring buffer capacity must be positive.")
        End If
        _capacity = capacity
        _slots = New DaemonEvent(capacity - 1) {}
    End Sub

    Public ReadOnly Property Capacity As Integer
        Get
            Return _capacity
        End Get
    End Property

    Public ReadOnly Property Count As Integer
        Get
            SyncLock _syncRoot
                Return _count
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property LatestSeq As Long
        Get
            SyncLock _syncRoot
                Return _latestSeq
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property OldestSeq As Long
        Get
            SyncLock _syncRoot
                Return If(_count = 0, 0L, _slots(_head).Seq)
            End SyncLock
        End Get
    End Property

    Public Function Append(
        kind As String,
        Optional scope As String = "",
        Optional payload As JsonElement? = Nothing,
        Optional timestampUtc As String = Nothing) As DaemonEvent

        If String.IsNullOrWhiteSpace(kind) Then
            Throw New ArgumentException("Event kind cannot be empty.", NameOf(kind))
        End If

        Dim ts = If(String.IsNullOrWhiteSpace(timestampUtc),
            DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture),
            timestampUtc)

        SyncLock _syncRoot
            _latestSeq += 1L
            Dim evt As New DaemonEvent With {
                .Seq = _latestSeq,
                .Kind = kind,
                .Scope = If(scope, ""),
                .TimestampUtc = ts,
                .Payload = payload
            }

            If _count < _capacity Then
                Dim tail = (_head + _count) Mod _capacity
                _slots(tail) = evt
                _count += 1
            Else
                _slots(_head) = evt
                _head = (_head + 1) Mod _capacity
            End If

            Return evt
        End SyncLock
    End Function

    Public Function AppendPayload(
        kind As String,
        scope As String,
        payloadValue As Object,
        Optional timestampUtc As String = Nothing) As DaemonEvent

        Return Append(kind, scope, DaemonProtocol.ToJsonElement(payloadValue), timestampUtc)
    End Function

    Public Function GetSince(sinceSeq As Long) As EventReplayResult
        SyncLock _syncRoot
            Dim oldest As Long = If(_count = 0, 0L, _slots(_head).Seq)
            Dim latest As Long = _latestSeq

            If sinceSeq < 0L Then
                Return New EventReplayResult(sinceSeq, latest, oldest, True, "invalid", Array.Empty(Of DaemonEvent)())
            End If

            If _count = 0 Then
                If sinceSeq = 0L Then
                    Return New EventReplayResult(sinceSeq, latest, oldest, False, "", Array.Empty(Of DaemonEvent)())
                End If
                Return New EventReplayResult(sinceSeq, latest, oldest, True, "ahead", Array.Empty(Of DaemonEvent)())
            End If

            If sinceSeq > latest Then
                Return New EventReplayResult(sinceSeq, latest, oldest, True, "ahead", Array.Empty(Of DaemonEvent)())
            End If

            If sinceSeq = latest Then
                Return New EventReplayResult(sinceSeq, latest, oldest, False, "", Array.Empty(Of DaemonEvent)())
            End If

            If sinceSeq < oldest - 1L Then
                Return New EventReplayResult(sinceSeq, latest, oldest, True, "evicted", Array.Empty(Of DaemonEvent)())
            End If

            Dim skipCount As Integer = CInt(sinceSeq - (oldest - 1L))
            Dim takeCount As Integer = _count - skipCount
            Dim result(takeCount - 1) As DaemonEvent
            For i = 0 To takeCount - 1
                result(i) = _slots((_head + skipCount + i) Mod _capacity)
            Next

            Return New EventReplayResult(sinceSeq, latest, oldest, False, "", result)
        End SyncLock
    End Function

    Public Sub Clear()
        SyncLock _syncRoot
            Array.Clear(_slots, 0, _slots.Length)
            _head = 0
            _count = 0
            _latestSeq = 0L
        End SyncLock
    End Sub
End Class
