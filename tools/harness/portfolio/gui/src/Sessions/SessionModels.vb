Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Text.Json.Serialization

''' <summary>
''' AI runtimes that PQShell can launch selectively or resume for a ticket or private project session.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum SessionRuntimeKind
    Claude = 0
    Codex = 1
    Gemini = 2
    Antigravity = 3
    RobotPass = 4
End Enum

''' <summary>
''' Scope of a selective session: targeted at one ticket or free-form inside a project repository.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum SessionScopeKind
    Ticket = 0
    Project = 1
End Enum

''' <summary>
''' Live lifecycle state of a tracked session.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum SessionState
    Launching = 0
    Running = 1
    WaitingForInput = 2
    Finished = 3
    Failed = 4
End Enum

''' <summary>
''' Safety classification governing whether launch requires explicit owner confirmation.
''' </summary>
<JsonConverter(GetType(JsonStringEnumConverter))>
Public Enum SessionSafetyKind
    Routine = 0
    ConfirmRequired = 1
End Enum

''' <summary>
''' Voice dictation hook delegate consumed by FormSessionLaunch (CANONR-0981) and registered by CANONR-0935.
''' Returns the transcribed prompt text to insert/append, or Nothing/empty string when cancelled.
''' </summary>
Public Delegate Function SessionVoiceInputHook(owner As IWin32Window, existingPrompt As String) As Task(Of String)

''' <summary>
''' Thread-safe registry for the optional voice dictation hook (hidden until CANONR-0935 registers one).
''' </summary>
Public NotInheritable Class SessionVoiceInputRegistry
    Private Shared ReadOnly HookLock As New Object()
    Private Shared _handler As SessionVoiceInputHook

    Private Sub New()
    End Sub

    Public Shared ReadOnly Property IsRegistered As Boolean
        Get
            SyncLock HookLock
                Return _handler IsNot Nothing
            End SyncLock
        End Get
    End Property

    Public Shared Sub Register(handler As SessionVoiceInputHook)
        If handler Is Nothing Then Throw New ArgumentNullException(NameOf(handler))
        SyncLock HookLock
            _handler = handler
        End SyncLock
    End Sub

    Public Shared Sub Unregister(Optional handler As SessionVoiceInputHook = Nothing)
        SyncLock HookLock
            If handler Is Nothing OrElse Object.ReferenceEquals(_handler, handler) Then
                _handler = Nothing
            End If
        End SyncLock
    End Sub

    Public Shared Function GetHandler() As SessionVoiceInputHook
        SyncLock HookLock
            Return _handler
        End SyncLock
    End Function
End Class

''' <summary>
''' Reusable workflow preset for ticket or private project sessions.
''' </summary>
Public Class SessionPreset
    Public Property Id As String = ""
    Public Property Name As String = ""
    Public Property Description As String = ""
    Public Property Scope As SessionScopeKind = SessionScopeKind.Ticket
    Public Property Safety As SessionSafetyKind = SessionSafetyKind.Routine
    Public Property IsBuiltIn As Boolean = False
    Public Property ProjectKey As String = ""
    Public Property PromptTemplate As String = ""
    Public Property SlashCommand As String = ""
    Public Property DefaultRuntime As SessionRuntimeKind?
    Public Property DefaultModel As String = ""
    Public Property DefaultEffort As String = ""
    Public Property RequiresCustomPrompt As Boolean = False
    Public Property UpdatedAtUtc As String = ""

    Public Function Clone() As SessionPreset
        Return New SessionPreset With {
            .Id = If(Id, ""),
            .Name = If(Name, ""),
            .Description = If(Description, ""),
            .Scope = Scope,
            .Safety = Safety,
            .IsBuiltIn = IsBuiltIn,
            .ProjectKey = If(ProjectKey, ""),
            .PromptTemplate = If(PromptTemplate, ""),
            .SlashCommand = If(SlashCommand, ""),
            .DefaultRuntime = DefaultRuntime,
            .DefaultModel = If(DefaultModel, ""),
            .DefaultEffort = If(DefaultEffort, ""),
            .RequiresCustomPrompt = RequiresCustomPrompt,
            .UpdatedAtUtc = If(UpdatedAtUtc, "")
        }
    End Function
End Class

''' <summary>
''' Input specification for building and launching a selective ticket or private project session.
''' Carries zero credentials.
''' </summary>
Public Class SessionLaunchRequest
    Public Property SessionId As String = ""
    Public Property Scope As SessionScopeKind = SessionScopeKind.Ticket
    Public Property Runtime As SessionRuntimeKind = SessionRuntimeKind.Claude
    Public Property RepoKey As String = ""
    Public Property RepoPath As String = ""
    Public Property TicketId As String = ""
    Public Property TicketTitle As String = ""
    Public Property PresetId As String = ""
    Public Property PresetName As String = ""
    Public Property Prompt As String = ""
    Public Property CustomPrompt As String = ""
    Public Property ModelOverride As String = ""
    Public Property EffortOverride As String = ""
    Public Property Safety As SessionSafetyKind = SessionSafetyKind.Routine
    Public Property ConfirmedOneWay As Boolean = False
    Public Property HoldRobots As Boolean?
    Public Property ResumeSessionId As String = ""
    Public Property IsResume As Boolean = False
    Public Property PreferExternalTerminal As Boolean = False
    Public Property RobotDrain As Boolean = False
    Public Property DisplayTitle As String = ""

    Public Function Clone() As SessionLaunchRequest
        Return New SessionLaunchRequest With {
            .SessionId = If(SessionId, ""),
            .Scope = Scope,
            .Runtime = Runtime,
            .RepoKey = If(RepoKey, ""),
            .RepoPath = If(RepoPath, ""),
            .TicketId = If(TicketId, ""),
            .TicketTitle = If(TicketTitle, ""),
            .PresetId = If(PresetId, ""),
            .PresetName = If(PresetName, ""),
            .Prompt = If(Prompt, ""),
            .CustomPrompt = If(CustomPrompt, ""),
            .ModelOverride = If(ModelOverride, ""),
            .EffortOverride = If(EffortOverride, ""),
            .Safety = Safety,
            .ConfirmedOneWay = ConfirmedOneWay,
            .HoldRobots = HoldRobots,
            .ResumeSessionId = If(ResumeSessionId, ""),
            .IsResume = IsResume,
            .PreferExternalTerminal = PreferExternalTerminal,
            .RobotDrain = RobotDrain,
            .DisplayTitle = If(DisplayTitle, "")
        }
    End Function
End Class

''' <summary>
''' Deterministic executable, argument list, quoted display forms, and non-credential warnings for a session command.
''' </summary>
Public Class SessionCommandSpec
    Public Property Runtime As SessionRuntimeKind = SessionRuntimeKind.Claude
    Public Property IsResume As Boolean = False
    Public Property Executable As String = ""
    Public Property Arguments As New List(Of String)()
    Public Property WorkingDirectory As String = ""
    Public Property PowerShellCommand As String = ""
    Public Property DisplayCommandLine As String = ""
    Public Property EnvironmentOverrides As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase)
    Public Property Warnings As New List(Of String)()

    Public Function Clone() As SessionCommandSpec
        Dim copy As New SessionCommandSpec With {
            .Runtime = Runtime,
            .IsResume = IsResume,
            .Executable = If(Executable, ""),
            .WorkingDirectory = If(WorkingDirectory, ""),
            .PowerShellCommand = If(PowerShellCommand, ""),
            .DisplayCommandLine = If(DisplayCommandLine, "")
        }
        If Arguments IsNot Nothing Then copy.Arguments.AddRange(Arguments)
        If Warnings IsNot Nothing Then copy.Warnings.AddRange(Warnings)
        If EnvironmentOverrides IsNot Nothing Then
            For Each kv As KeyValuePair(Of String, String) In EnvironmentOverrides
                copy.EnvironmentOverrides(kv.Key) = kv.Value
            Next
        End If
        Return copy
    End Function
End Class

''' <summary>
''' Tracked live or historical session entry displayed in Active and Recent Sessions views.
''' </summary>
Public Class SessionRecord
    Public Property SessionId As String = ""
    Public Property RuntimeSessionId As String = ""
    Public Property Scope As SessionScopeKind = SessionScopeKind.Ticket
    Public Property Runtime As SessionRuntimeKind = SessionRuntimeKind.Claude
    Public Property State As SessionState = SessionState.Launching
    Public Property Safety As SessionSafetyKind = SessionSafetyKind.Routine
    Public Property RepoKey As String = ""
    Public Property RepoPath As String = ""
    Public Property TicketId As String = ""
    Public Property TicketTitle As String = ""
    Public Property PresetId As String = ""
    Public Property PresetName As String = ""
    Public Property PromptSummary As String = ""
    Public Property LastPrompt As String = ""
    Public Property Model As String = ""
    Public Property Effort As String = ""
    Public Property HostId As String = ""
    Public Property HostHandle As String = ""
    Public Property ProcessId As Integer = 0
    Public Property WindowHandle As Long = 0
    Public Property HoldRobots As Boolean = False
    Public Property IsExternalDiscovered As Boolean = False
    Public Property StartedAtUtc As String = ""
    Public Property LastActivityAtUtc As String = ""
    Public Property EndedAtUtc As String = ""
    Public Property ExitCode As Integer?
    Public Property StatusDetail As String = ""

    <JsonIgnore>
    Public ReadOnly Property IsActive As Boolean
        Get
            Return State = SessionState.Launching OrElse
                   State = SessionState.Running OrElse
                   State = SessionState.WaitingForInput
        End Get
    End Property

    <JsonIgnore>
    Public ReadOnly Property CanResume As Boolean
        Get
            If String.IsNullOrWhiteSpace(RepoPath) Then Return False
            If Runtime = SessionRuntimeKind.RobotPass Then
                If Scope = SessionScopeKind.Ticket Then
                    Return Not String.IsNullOrWhiteSpace(RepoKey) AndAlso Not String.IsNullOrWhiteSpace(TicketId)
                End If
                Return Not String.IsNullOrWhiteSpace(RepoKey)
            End If
            Return Not String.IsNullOrWhiteSpace(RuntimeSessionId) OrElse
                   Not String.IsNullOrWhiteSpace(LastPrompt) OrElse
                   Not String.IsNullOrWhiteSpace(PresetId)
        End Get
    End Property

    Public Function GetElapsed(Optional nowUtc As DateTime? = Nothing) As TimeSpan
        Dim started As DateTimeOffset
        If String.IsNullOrWhiteSpace(StartedAtUtc) OrElse
           Not DateTimeOffset.TryParse(StartedAtUtc, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal Or DateTimeStyles.AdjustToUniversal, started) Then
            Return TimeSpan.Zero
        End If

        Dim endPoint As DateTimeOffset
        If Not String.IsNullOrWhiteSpace(EndedAtUtc) AndAlso
           DateTimeOffset.TryParse(EndedAtUtc, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal Or DateTimeStyles.AdjustToUniversal, endPoint) Then
            Dim finishedElapsed = endPoint - started
            Return If(finishedElapsed < TimeSpan.Zero, TimeSpan.Zero, finishedElapsed)
        End If

        Dim reference As DateTimeOffset = If(nowUtc.HasValue, New DateTimeOffset(DateTime.SpecifyKind(nowUtc.Value, DateTimeKind.Utc)), DateTimeOffset.UtcNow)
        Dim elapsed = reference - started
        Return If(elapsed < TimeSpan.Zero, TimeSpan.Zero, elapsed)
    End Function

    Public Function Clone() As SessionRecord
        Return New SessionRecord With {
            .SessionId = If(SessionId, ""),
            .RuntimeSessionId = If(RuntimeSessionId, ""),
            .Scope = Scope,
            .Runtime = Runtime,
            .State = State,
            .Safety = Safety,
            .RepoKey = If(RepoKey, ""),
            .RepoPath = If(RepoPath, ""),
            .TicketId = If(TicketId, ""),
            .TicketTitle = If(TicketTitle, ""),
            .PresetId = If(PresetId, ""),
            .PresetName = If(PresetName, ""),
            .PromptSummary = If(PromptSummary, ""),
            .LastPrompt = If(LastPrompt, ""),
            .Model = If(Model, ""),
            .Effort = If(Effort, ""),
            .HostId = If(HostId, ""),
            .HostHandle = If(HostHandle, ""),
            .ProcessId = ProcessId,
            .WindowHandle = WindowHandle,
            .HoldRobots = HoldRobots,
            .IsExternalDiscovered = IsExternalDiscovered,
            .StartedAtUtc = If(StartedAtUtc, ""),
            .LastActivityAtUtc = If(LastActivityAtUtc, ""),
            .EndedAtUtc = If(EndedAtUtc, ""),
            .ExitCode = ExitCode,
            .StatusDetail = If(StatusDetail, "")
        }
    End Function
End Class

''' <summary>
''' Result returned by an ISessionHostAdapter when launching a session.
''' </summary>
Public Class SessionHostLaunchResult
    Public Property Success As Boolean = False
    Public Property HostId As String = ""
    Public Property HostHandle As String = ""
    Public Property ProcessId As Integer = 0
    Public Property WindowHandle As Long = 0
    Public Property ErrorMessage As String = ""

    Public Function Clone() As SessionHostLaunchResult
        Return New SessionHostLaunchResult With {
            .Success = Success,
            .HostId = If(HostId, ""),
            .HostHandle = If(HostHandle, ""),
            .ProcessId = ProcessId,
            .WindowHandle = WindowHandle,
            .ErrorMessage = If(ErrorMessage, "")
        }
    End Function
End Class

''' <summary>
''' Pluggable host adapter for launching, focusing, popping out, and stopping sessions.
''' Implemented by ExternalTerminalSessionHost (CANONR-0975) and the future Embedded Deck host (CANONR-0931).
''' </summary>
Public Interface ISessionHostAdapter
    ReadOnly Property HostId As String
    ReadOnly Property DisplayName As String
    ReadOnly Property IsEmbedded As Boolean
    ReadOnly Property IsAvailable As Boolean
    ReadOnly Property SupportsPopOut As Boolean

    Function Launch(request As SessionLaunchRequest, command As SessionCommandSpec) As SessionHostLaunchResult
    Function Focus(record As SessionRecord) As Boolean
    Function PopOut(record As SessionRecord, command As SessionCommandSpec) As SessionHostLaunchResult
    Function IsAlive(record As SessionRecord) As Boolean
    Function Terminate(record As SessionRecord) As Boolean
End Interface

''' <summary>
''' Display labels, default executables, provider keys, and safe parsers for SessionRuntimeKind.
''' </summary>
Public NotInheritable Class SessionRuntimeMetadata
    Private Sub New()
    End Sub

    Public Shared Function GetDisplayName(runtime As SessionRuntimeKind) As String
        Select Case runtime
            Case SessionRuntimeKind.Claude
                Return "Claude"
            Case SessionRuntimeKind.Codex
                Return "Codex"
            Case SessionRuntimeKind.Gemini
                Return "Gemini"
            Case SessionRuntimeKind.Antigravity
                Return "Antigravity"
            Case SessionRuntimeKind.RobotPass
                Return "Robot pass (pq)"
            Case Else
                Return runtime.ToString()
        End Select
    End Function

    Public Shared Function GetDefaultExecutable(runtime As SessionRuntimeKind) As String
        Select Case runtime
            Case SessionRuntimeKind.Claude
                Return "claude"
            Case SessionRuntimeKind.Codex
                Return "codex"
            Case SessionRuntimeKind.Gemini
                Return "gemini"
            Case SessionRuntimeKind.Antigravity
                Return "agy"
            Case SessionRuntimeKind.RobotPass
                Return "pwsh"
            Case Else
                Return "claude"
        End Select
    End Function

    Public Shared Function GetProviderKey(runtime As SessionRuntimeKind) As String
        Select Case runtime
            Case SessionRuntimeKind.Claude
                Return "claude"
            Case SessionRuntimeKind.Codex
                Return "codex"
            Case SessionRuntimeKind.Gemini
                Return "gemini-plan"
            Case SessionRuntimeKind.Antigravity
                Return "gemini"
            Case SessionRuntimeKind.RobotPass
                Return ""
            Case Else
                Return ""
        End Select
    End Function

    Public Shared Function TryParseRuntime(value As String, ByRef runtime As SessionRuntimeKind) As Boolean
        runtime = SessionRuntimeKind.Claude
        If String.IsNullOrWhiteSpace(value) Then Return False
        Select Case value.Trim().ToLowerInvariant()
            Case "claude", "anthropic"
                runtime = SessionRuntimeKind.Claude
                Return True
            Case "codex", "openai"
                runtime = SessionRuntimeKind.Codex
                Return True
            Case "gemini", "gemini-plan", "google"
                runtime = SessionRuntimeKind.Gemini
                Return True
            Case "antigravity", "agy"
                runtime = SessionRuntimeKind.Antigravity
                Return True
            Case "robotpass", "robot", "pq"
                runtime = SessionRuntimeKind.RobotPass
                Return True
            Case Else
                Return False
        End Select
    End Function
End Class
