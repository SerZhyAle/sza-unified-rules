Option Explicit On
Option Strict On

Imports System.Text.RegularExpressions

''' <summary>
''' What the owner decided in the review dialog for one voice task.
''' </summary>
Public Class VoiceTaskSubmissionRequest
    Public Property ProjectKey As String = ""
    ''' <summary>Transcript exactly as spoken; may be Nothing or empty when transcription failed.</summary>
    Public Property Transcript As VoiceTranscriptionResult
    ''' <summary>The original recording. Always attached.</summary>
    Public Property WavPath As String = ""
    ''' <summary>Pasted screenshots and logs.</summary>
    Public Property ExtraAttachments As New List(Of String)()
    Public Property TaskType As VoiceTaskType = VoiceTaskType.Feature
    Public Property Pin As Boolean = False
    ''' <summary>Empty keeps the draft tool's default grade.</summary>
    Public Property Complexity As String = ""
    Public Property AllowClosedDuplicate As Boolean = False
    ''' <summary>Copied from the routing hint; only changes the message, never what runs.</summary>
    Public Property HasReleaseOrPublishPhrase As Boolean = False
End Class

''' <summary>
''' The exact draft call that will be made: nothing else is ever run for a voice task.
''' </summary>
Public Class VoiceTaskSubmissionPlan
    Public Property ProjectKey As String = ""
    Public Property Slug As String = ""
    Public Property TextContent As String = ""
    Public Property Attachments As New List(Of String)()
    Public Property Pin As Boolean = False
    Public Property Complexity As String = ""
    Public Property AllowClosedDuplicate As Boolean = False
    Public Property VoiceOnlyStub As Boolean = False
    Public Property ErrorMessage As String = ""

    Public ReadOnly Property IsValid As Boolean
        Get
            Return ErrorMessage.Length = 0
        End Get
    End Property
End Class

Public Class VoiceTaskSubmissionResult
    Public Property Succeeded As Boolean = False
    Public Property ProjectKey As String = ""
    Public Property TicketId As String = ""
    Public Property SpecFile As String = ""
    Public Property QueueVerdict As String = ""
    Public Property Message As String = ""
    Public Property ExitCode As Integer = 0
    Public Property VoiceOnlyStub As Boolean = False

    Public ReadOnly Property DraftedPair As String
        Get
            If ProjectKey.Length = 0 OrElse TicketId.Length = 0 Then Return ""
            Return ProjectKey & ":" & TicketId
        End Get
    End Property
End Class

''' <summary>Runs the draft call. The default goes through PqCli; tests and callers may inject another.</summary>
Public Delegate Function VoiceDraftRunner(plan As VoiceTaskSubmissionPlan) As Task(Of CliResult)

''' <summary>
''' Files a voice task as a Draft through PqCli.DraftSpecAsync (spec-draft.ps1). The transcript goes in verbatim, the
''' original recording is always attached, and nothing here can release, publish, tag or upload anything.
''' </summary>
Public Class VoiceTaskSubmissionService
    Public Const VoiceOnlyStubText As String =
        "Voice task: no transcript was produced (transcription failed or the recording was silent). " &
        "The original recording is attached to this ticket; listen to it and restate the request."

    Private Shared ReadOnly DraftedLineRegex As New Regex(
        "^drafted\s+(?<key>[^:\s]+):(?<id>\S+)\s+file=(?<file>.*?)\s+priority=(?<pri>\S+)\s+pq=(?<pq>\S+)\s*$",
        RegexOptions.Multiline Or RegexOptions.CultureInvariant)

    Private ReadOnly _runner As VoiceDraftRunner

    Public Sub New()
        _runner = New VoiceDraftRunner(AddressOf RunThroughPqCli)
    End Sub

    Public Sub New(runner As VoiceDraftRunner)
        If runner Is Nothing Then
            _runner = New VoiceDraftRunner(AddressOf RunThroughPqCli)
        Else
            _runner = runner
        End If
    End Sub

    Private Shared Function RunThroughPqCli(plan As VoiceTaskSubmissionPlan) As Task(Of CliResult)
        Return PqCli.DraftSpecAsync(plan.ProjectKey, plan.Slug, plan.TextContent, plan.Complexity, plan.Pin,
                                    plan.Attachments, plan.AllowClosedDuplicate)
    End Function

    ''' <summary>
    ''' Pure assembly of the draft call: slug by task type, transcript or voice-only stub as the text, the WAV first in
    ''' the attachment list followed by the extras (no repeats), and the pin flag. A missing project or recording gives
    ''' an invalid plan, so nothing is filed and audio is never left behind.
    ''' </summary>
    Public Shared Function BuildPlan(request As VoiceTaskSubmissionRequest) As VoiceTaskSubmissionPlan
        Dim plan As New VoiceTaskSubmissionPlan()
        If request Is Nothing Then
            plan.ErrorMessage = "No voice task to file."
            Return plan
        End If
        If String.IsNullOrWhiteSpace(request.ProjectKey) Then
            plan.ErrorMessage = "Pick the project this task belongs to."
            Return plan
        End If
        If String.IsNullOrWhiteSpace(request.WavPath) Then
            plan.ErrorMessage = "The original recording is missing, so nothing was filed."
            Return plan
        End If

        plan.ProjectKey = request.ProjectKey.Trim()
        plan.Slug = SlugFor(request.TaskType)
        plan.Pin = request.Pin
        plan.Complexity = If(request.Complexity, "").Trim()
        plan.AllowClosedDuplicate = request.AllowClosedDuplicate

        Dim hasText = request.Transcript IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(request.Transcript.VerbatimText)
        plan.VoiceOnlyStub = Not hasText
        plan.TextContent = If(hasText, request.Transcript.VerbatimText, VoiceOnlyStubText)

        plan.Attachments.Add(request.WavPath)
        If request.ExtraAttachments IsNot Nothing Then
            For Each extra In request.ExtraAttachments
                If String.IsNullOrWhiteSpace(extra) Then Continue For
                Dim known = False
                For Each existing In plan.Attachments
                    If String.Equals(existing, extra, StringComparison.OrdinalIgnoreCase) Then known = True
                Next
                If Not known Then plan.Attachments.Add(extra)
            Next
        End If
        Return plan
    End Function

    Public Shared Function SlugFor(taskType As VoiceTaskType) As String
        Select Case taskType
            Case VoiceTaskType.Hotfix
                Return "hotfix-"
            Case VoiceTaskType.Bug
                Return "bugfix-"
            Case Else
                Return ""
        End Select
    End Function

    ''' <summary>
    ''' Reads the last line spec-draft prints: drafted key:id file=path priority=n pq=verdict. Returns Nothing when
    ''' the output holds no such line.
    ''' </summary>
    Public Shared Function ParseDraftedLine(output As String) As VoiceTaskSubmissionResult
        If String.IsNullOrWhiteSpace(output) Then Return Nothing
        Dim last As Match = Nothing
        For Each m As Match In DraftedLineRegex.Matches(output)
            last = m
        Next
        If last Is Nothing Then Return Nothing
        Return New VoiceTaskSubmissionResult With {
            .Succeeded = True,
            .ProjectKey = last.Groups("key").Value,
            .TicketId = last.Groups("id").Value,
            .SpecFile = last.Groups("file").Value.Trim(),
            .QueueVerdict = last.Groups("pq").Value
        }
    End Function

    Public Async Function SubmitAsync(request As VoiceTaskSubmissionRequest) As Task(Of VoiceTaskSubmissionResult)
        Dim plan = BuildPlan(request)
        If Not plan.IsValid Then
            Return New VoiceTaskSubmissionResult With {.Message = plan.ErrorMessage, .ExitCode = -1}
        End If
        For Each attachmentPath In plan.Attachments
            If Not File.Exists(attachmentPath) Then
                Return New VoiceTaskSubmissionResult With {
                    .ProjectKey = plan.ProjectKey,
                    .ExitCode = -1,
                    .Message = "An attachment was not found, so nothing was filed: " & attachmentPath
                }
            End If
        Next

        Dim cli As CliResult
        Try
            cli = Await _runner(plan)
        Catch ex As Exception
            Return New VoiceTaskSubmissionResult With {.ProjectKey = plan.ProjectKey, .ExitCode = -1, .Message = ex.Message}
        End Try

        If cli Is Nothing Then
            Return New VoiceTaskSubmissionResult With {.ProjectKey = plan.ProjectKey, .ExitCode = -1, .Message = "The draft tool returned no result."}
        End If
        If Not cli.Success Then
            Return New VoiceTaskSubmissionResult With {
                .ProjectKey = plan.ProjectKey,
                .ExitCode = cli.ExitCode,
                .Message = cli.Message
            }
        End If

        Dim parsed = ParseDraftedLine(cli.Output)
        If parsed Is Nothing Then
            Return New VoiceTaskSubmissionResult With {
                .ProjectKey = plan.ProjectKey,
                .ExitCode = cli.ExitCode,
                .Message = "The draft tool finished but printed no drafted line: " & cli.Message
            }
        End If
        parsed.ExitCode = cli.ExitCode
        parsed.VoiceOnlyStub = plan.VoiceOnlyStub
        parsed.Message = If(request.HasReleaseOrPublishPhrase,
                            "Filed as a Draft only. Nothing is released or published from voice.",
                            "Filed as a Draft.")
        Return parsed
    End Function
End Class
