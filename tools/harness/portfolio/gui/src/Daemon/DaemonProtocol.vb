Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.IO.Pipes
Imports System.Security.AccessControl
Imports System.Security.Cryptography
Imports System.Security.Principal
Imports System.Text.Encodings.Web
Imports System.Text.Json.Serialization

Public Enum DaemonHealthState
    Connected = 0
    Syncing = 1
    Updating = 2
    Reconnecting = 3
End Enum

Public Enum DaemonCommandLane
    Urgent = 0
    Mutation = 1
    ReadProbe = 2
End Enum

Public NotInheritable Class DaemonMessageTypes
    Public Const Hello As String = "hello"
    Public Const Welcome As String = "welcome"
    Public Const Subscribe As String = "subscribe"
    Public Const Ping As String = "ping"
    Public Const Pong As String = "pong"
    Public Const SnapshotRequest As String = "snapshot.request"
    Public Const Snapshot As String = "snapshot"
    Public Const DeltaEvent As String = "event.delta"
    Public Const ResyncRequired As String = "resync.required"
    Public Const CommandRequest As String = "command.request"
    Public Const CommandResponse As String = "command.response"
    Public Const SetStayAlive As String = "daemon.stayAlive"
    Public Const HealthChanged As String = "daemon.health"
    Public Const DaemonUpdating As String = "daemon.updating"
    Public Const DaemonShutdown As String = "daemon.shutdown"
    Public Const ErrorMessage As String = "error"

    Private Sub New()
    End Sub
End Class

Public Class DaemonEnvelope
    <JsonPropertyName("v")>
    Public Property Version As Integer = DaemonProtocol.ProtocolVersion

    <JsonPropertyName("type")>
    Public Property MessageType As String = ""

    <JsonPropertyName("reqId")>
    Public Property RequestId As String = ""

    <JsonPropertyName("seq")>
    Public Property Seq As Long = 0

    <JsonPropertyName("ts")>
    Public Property TimestampUtc As String = ""

    <JsonPropertyName("ok")>
    Public Property Ok As Boolean = True

    <JsonPropertyName("error")>
    Public Property ErrorMessage As String = ""

    <JsonPropertyName("payload")>
    Public Property Payload As JsonElement?
End Class

Public NotInheritable Class DaemonProtocol
    Public Const ProtocolVersion As Integer = 1
    Public Const MinSupportedProtocolVersion As Integer = 1
    Public Const MaxSupportedProtocolVersion As Integer = 1
    Public Const PipeNamePrefix As String = "sza-pqshell"
    Public Const PipeHashHexLength As Integer = 12
    Public Const MaxFrameBytes As Integer = 16 * 1024 * 1024
    Public Const DefaultEventBufferCapacity As Integer = 512
    Public Const PipeBufferSize As Integer = 65536

    Private Shared ReadOnly WireJsonOptions As New JsonSerializerOptions With {
        .WriteIndented = False,
        .DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        .PropertyNameCaseInsensitive = True,
        .Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping
    }

    Private Sub New()
    End Sub

    Public Shared Function IsSupportedVersion(version As Integer) As Boolean
        Return version >= MinSupportedProtocolVersion AndAlso version <= MaxSupportedProtocolVersion
    End Function

    Public Shared Function ToJsonElement(value As Object) As JsonElement?
        If value Is Nothing Then Return Nothing
        Return JsonSerializer.SerializeToElement(value, WireJsonOptions)
    End Function

    Public Shared Function SerializeFrame(envelope As DaemonEnvelope) As String
        If envelope Is Nothing Then
            Throw New ArgumentNullException(NameOf(envelope))
        End If
        If Not IsSupportedVersion(envelope.Version) Then
            Throw New InvalidOperationException(
                "Unsupported protocol version " & envelope.Version.ToString(CultureInfo.InvariantCulture) & ".")
        End If
        If String.IsNullOrWhiteSpace(envelope.MessageType) Then
            Throw New ArgumentException("Envelope message type cannot be empty.", NameOf(envelope))
        End If
        If String.IsNullOrWhiteSpace(envelope.TimestampUtc) Then
            envelope.TimestampUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
        End If

        Dim json = JsonSerializer.Serialize(envelope, WireJsonOptions)
        If json.IndexOf(ChrW(10)) >= 0 OrElse json.IndexOf(ChrW(13)) >= 0 Then
            Throw New InvalidOperationException("Serialized NDJSON frame must not contain embedded line breaks.")
        End If

        Dim frame = json & vbLf
        If Encoding.UTF8.GetByteCount(frame) > MaxFrameBytes Then
            Throw New InvalidOperationException("Serialized frame exceeds maximum allowed size.")
        End If
        Return frame
    End Function

    Public Shared Function TryDeserializeFrame(line As String, ByRef envelope As DaemonEnvelope, ByRef errorReason As String) As Boolean
        envelope = Nothing
        errorReason = ""

        If String.IsNullOrWhiteSpace(line) Then
            errorReason = "Empty frame."
            Return False
        End If
        If Encoding.UTF8.GetByteCount(line) > MaxFrameBytes Then
            errorReason = "Frame exceeds maximum allowed size."
            Return False
        End If

        Dim trimmed = line.TrimEnd(New Char() {ChrW(13), ChrW(10)})
        Dim parsed As DaemonEnvelope
        Try
            parsed = JsonSerializer.Deserialize(Of DaemonEnvelope)(trimmed, WireJsonOptions)
        Catch ex As JsonException
            errorReason = "Invalid JSON frame: " & ex.Message
            Return False
        End Try

        If parsed Is Nothing Then
            errorReason = "Frame deserialized to null."
            Return False
        End If
        If Not IsSupportedVersion(parsed.Version) Then
            errorReason = "Unsupported protocol version " & parsed.Version.ToString(CultureInfo.InvariantCulture) & "."
            Return False
        End If
        If String.IsNullOrWhiteSpace(parsed.MessageType) Then
            errorReason = "Frame missing message type."
            Return False
        End If

        envelope = parsed
        Return True
    End Function

    Public Shared Function CreateRequest(
        messageType As String,
        Optional requestId As String = "",
        Optional payload As Object = Nothing) As DaemonEnvelope

        Return New DaemonEnvelope With {
            .Version = ProtocolVersion,
            .MessageType = messageType,
            .RequestId = If(requestId, ""),
            .TimestampUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture),
            .Ok = True,
            .Payload = ToJsonElement(payload)
        }
    End Function

    Public Shared Function CreateEventEnvelope(evt As DaemonEvent) As DaemonEnvelope
        If evt Is Nothing Then
            Throw New ArgumentNullException(NameOf(evt))
        End If

        Return New DaemonEnvelope With {
            .Version = ProtocolVersion,
            .MessageType = DaemonMessageTypes.DeltaEvent,
            .Seq = evt.Seq,
            .TimestampUtc = If(String.IsNullOrWhiteSpace(evt.TimestampUtc),
                DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture),
                evt.TimestampUtc),
            .Ok = True,
            .Payload = ToJsonElement(evt)
        }
    End Function

    Public Shared Function CreateErrorEnvelope(
        requestId As String,
        errorMessage As String,
        Optional seq As Long = 0) As DaemonEnvelope

        Return New DaemonEnvelope With {
            .Version = ProtocolVersion,
            .MessageType = DaemonMessageTypes.ErrorMessage,
            .RequestId = If(requestId, ""),
            .Seq = seq,
            .TimestampUtc = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture),
            .Ok = False,
            .ErrorMessage = If(errorMessage, "")
        }
    End Function

    Public Shared Function GetCurrentUserSid() As SecurityIdentifier
        Using identity = WindowsIdentity.GetCurrent()
            If identity Is Nothing OrElse identity.User Is Nothing Then
                Throw New InvalidOperationException("Could not resolve current Windows user SID.")
            End If
            Return identity.User
        End Using
    End Function

    Public Shared Function NormalizePortfolioRoot(portfolioRoot As String) As String
        If String.IsNullOrWhiteSpace(portfolioRoot) Then
            Throw New ArgumentException("Portfolio root cannot be empty.", NameOf(portfolioRoot))
        End If

        Dim full = Path.GetFullPath(portfolioRoot.Trim())
        full = full.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)
        If full.Length = 2 AndAlso full(1) = ":"c Then
            full &= Path.DirectorySeparatorChar
        End If
        Return full.ToLowerInvariant()
    End Function

    Public Shared Function ComputeStableHashHex(value As String, Optional hexLength As Integer = PipeHashHexLength) As String
        Dim inputBytes = Encoding.UTF8.GetBytes(If(value, ""))
        Dim hashBytes = SHA256.HashData(inputBytes)
        Dim hex = Convert.ToHexString(hashBytes).ToLowerInvariant()
        Dim clamped = Math.Max(1, Math.Min(64, hexLength))
        Return hex.Substring(0, clamped)
    End Function

    Public Shared Function GetPipeName(portfolioRoot As String, Optional userSid As String = Nothing) As String
        Dim sidValue = If(String.IsNullOrWhiteSpace(userSid), GetCurrentUserSid().Value, userSid.Trim())
        Dim userSidHash = ComputeStableHashHex(sidValue.ToUpperInvariant(), PipeHashHexLength)
        Dim portfolioRootHash = ComputeStableHashHex(NormalizePortfolioRoot(portfolioRoot), PipeHashHexLength)
        Return $"{PipeNamePrefix}-{userSidHash}-{portfolioRootHash}"
    End Function

    Public Shared Function GetMutexName(portfolioRoot As String, Optional userSid As String = Nothing) As String
        Return "Local\" & GetPipeName(portfolioRoot, userSid) & "-mutex"
    End Function

    Public Shared Function IsValidPipeName(pipeName As String) As Boolean
        If String.IsNullOrEmpty(pipeName) OrElse pipeName.Length > 200 Then Return False
        Dim prefix = PipeNamePrefix & "-"
        If Not pipeName.StartsWith(prefix, StringComparison.Ordinal) Then Return False
        For i = 0 To pipeName.Length - 1
            Dim ch = pipeName(i)
            Dim isLower = ch >= "a"c AndAlso ch <= "z"c
            Dim isDigit = ch >= "0"c AndAlso ch <= "9"c
            If Not (isLower OrElse isDigit OrElse ch = "-"c) Then Return False
        Next
        Return True
    End Function

    Public Shared Function CreateCurrentUserPipeSecurity(Optional ownerSid As SecurityIdentifier = Nothing) As PipeSecurity
        Dim sid = If(ownerSid, GetCurrentUserSid())
        Dim security As New PipeSecurity()
        security.SetAccessRuleProtection(isProtected:=True, preserveInheritance:=False)
        security.SetOwner(sid)
        security.AddAccessRule(New PipeAccessRule(sid, PipeAccessRights.FullControl, AccessControlType.Allow))
        Return security
    End Function

    Public Shared Function CreateServerPipe(
        pipeName As String,
        Optional maxNumberOfServerInstances As Integer = NamedPipeServerStream.MaxAllowedServerInstances,
        Optional ownerSid As SecurityIdentifier = Nothing) As NamedPipeServerStream

        If Not IsValidPipeName(pipeName) Then
            Throw New ArgumentException("Invalid daemon pipe name.", NameOf(pipeName))
        End If
        Dim security = CreateCurrentUserPipeSecurity(ownerSid)
        ' NamedPipeServerStreamAcl.Create forbids combining non-null pipeSecurity with PipeOptions.CurrentUserOnly;
        ' security already enforces a protected current-user-SID-only ACL.
        Return NamedPipeServerStreamAcl.Create(
            pipeName,
            PipeDirection.InOut,
            maxNumberOfServerInstances,
            PipeTransmissionMode.Byte,
            PipeOptions.Asynchronous,
            PipeBufferSize,
            PipeBufferSize,
            security,
            HandleInheritability.None)
    End Function

    Public Shared Function CreateClientPipe(pipeName As String) As NamedPipeClientStream
        If Not IsValidPipeName(pipeName) Then
            Throw New ArgumentException("Invalid daemon pipe name.", NameOf(pipeName))
        End If
        Return New NamedPipeClientStream(
            ".",
            pipeName,
            PipeDirection.InOut,
            PipeOptions.Asynchronous Or PipeOptions.CurrentUserOnly)
    End Function
End Class
