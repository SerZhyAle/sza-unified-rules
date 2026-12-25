Option Explicit On
Option Strict On

''' <summary>
''' Request passed to VoiceRemarksRegistry handlers for Quiz/Approval remarks boxes
''' and inline comments (CANONR-0937). Never creates a separate unrelated ticket.
''' </summary>
Public Class VoiceRemarksRequest
    Public Property SurfaceId As String = ""
    Public Property TargetId As String = ""
    Public Property ProjectKey As String = ""
    Public Property ExistingText As String = ""
End Class

''' <summary>
''' Outcome of inline remarks dictation. Preserves original audio and never files a ticket.
''' </summary>
Public Class VoiceRemarksResult
    Public Property Succeeded As Boolean = False
    Public Property Cancelled As Boolean = False
    Public Property FellBackToTyping As Boolean = False
    Public Property VerbatimText As String = ""
    Public Property CombinedText As String = ""
    Public Property PreservedAudioPath As String = ""
    Public Property ErrorMessage As String = ""
    Public Property MicDiagnostic As VoiceMicDiagnostic
End Class

''' <summary>
''' Delegate capturing spoken wording directly into a Quiz/Approval remarks box without creating a ticket.
''' </summary>
Public Delegate Function VoiceRemarksDictationHandler(owner As IWin32Window, request As VoiceRemarksRequest) As Task(Of VoiceRemarksResult)

''' <summary>
''' Thread-safe decoupled registry seam allowing Quiz/Approval remarks surfaces (CANONR-0937)
''' to invoke inline voice dictation with zero dead buttons.
''' </summary>
Public NotInheritable Class VoiceRemarksRegistry
    Private Shared ReadOnly HookLock As New Object()
    Private Shared _handler As VoiceRemarksDictationHandler = Nothing

    Public Shared Event HooksChanged As EventHandler

    Private Sub New()
    End Sub

    Public Shared ReadOnly Property IsRegistered As Boolean
        Get
            SyncLock HookLock
                Return _handler IsNot Nothing
            End SyncLock
        End Get
    End Property

    Public Shared Sub Register(handler As VoiceRemarksDictationHandler)
        If handler Is Nothing Then Throw New ArgumentNullException(NameOf(handler))
        SyncLock HookLock
            _handler = handler
        End SyncLock
        RaiseEvent HooksChanged(Nothing, EventArgs.Empty)
    End Sub

    Public Shared Sub Unregister(Optional handler As VoiceRemarksDictationHandler = Nothing)
        Dim changed = False
        SyncLock HookLock
            If _handler IsNot Nothing AndAlso (handler Is Nothing OrElse Object.ReferenceEquals(_handler, handler)) Then
                _handler = Nothing
                changed = True
            End If
        End SyncLock
        If changed Then
            RaiseEvent HooksChanged(Nothing, EventArgs.Empty)
        End If
    End Sub

    Public Shared Function GetHandler() As VoiceRemarksDictationHandler
        SyncLock HookLock
            Return _handler
        End SyncLock
    End Function

    Public Shared Function TryDictateRemarksAsync(
        owner As IWin32Window,
        request As VoiceRemarksRequest) As Task(Of VoiceRemarksResult)

        Dim handler = GetHandler()
        If handler Is Nothing Then
            Dim existing = If(request IsNot Nothing AndAlso request.ExistingText IsNot Nothing, request.ExistingText, "")
            Return Task.FromResult(New VoiceRemarksResult With {
                .Succeeded = False,
                .CombinedText = existing,
                .ErrorMessage = "Voice remarks dictation is not configured."
            })
        End If

        Return handler(owner, If(request, New VoiceRemarksRequest()))
    End Function
End Class
