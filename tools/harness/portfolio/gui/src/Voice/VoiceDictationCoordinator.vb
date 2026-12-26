Option Explicit On
Option Strict On

''' <summary>
''' Payload carried when handing a voice capture (or Type Instead fallback) to FormNewSpec.
''' </summary>
Public Class VoiceNewSpecHandoff
    Public Property ProjectKey As String = ""
    Public Property TaskType As VoiceTaskType = VoiceTaskType.Feature
    Public Property Pin As Boolean = False
    Public Property TranscriptText As String = ""
    Public Property AudioPath As String = ""
    Public Property ExtraAttachments As New List(Of String)()
    Public Property FromTypeInstead As Boolean = False
End Class

''' <summary>
''' Outcome of one CaptureTaskAsync session (which may file multiple tasks back-to-back via Create &amp; Record Next).
''' </summary>
Public Class VoiceTaskCaptureSessionResult
    Public Property FiledTasks As New List(Of VoiceTaskSubmissionResult)()
    Public Property FellBackToTyping As Boolean = False
    Public Property OpenedInNewSpec As Boolean = False
    Public Property NewSpecHandoff As VoiceNewSpecHandoff
    Public Property Cancelled As Boolean = False
    Public Property ErrorMessage As String = ""

    Public ReadOnly Property AnyTaskFiled As Boolean
        Get
            Return FiledTasks.Count > 0
        End Get
    End Property
End Class

''' <summary>
''' Outcome of inline dictation (DictateInlineTextAsync). Never files a separate ticket.
''' </summary>
Public Class VoiceInlineDictationResult
    Public Property Succeeded As Boolean = False
    Public Property VerbatimText As String = ""
    Public Property CombinedText As String = ""
    Public Property PreservedAudioPath As String = ""
    Public Property DurationSeconds As Double = 0.0
    Public Property SelectedLanguage As VoiceLanguageMode = VoiceLanguageMode.Auto
    Public Property FellBackToTyping As Boolean = False
    Public Property Cancelled As Boolean = False
    Public Property MicDiagnostic As VoiceMicDiagnostic
    Public Property WarningMessage As String = ""
    Public Property ErrorMessage As String = ""

    Public ReadOnly Property HasText As Boolean
        Get
            Return Not String.IsNullOrWhiteSpace(VerbatimText)
        End Get
    End Property

    Public ReadOnly Property HasAudio As Boolean
        Get
            Return Not String.IsNullOrWhiteSpace(PreservedAudioPath)
        End Get
    End Property
End Class

''' <summary>Runs the recording overlay dialog (default opens FormVoiceRecorderOverlay; injectable for tests).</summary>
Public Delegate Function VoiceOverlayRunner(owner As IWin32Window, settings As VoiceSettingsData, inlineMode As Boolean) As VoiceOverlayResult

''' <summary>Runs the review card dialog (default opens FormVoiceReviewCard; injectable for tests).</summary>
Public Delegate Function VoiceReviewRunner(
    owner As IWin32Window,
    recording As VoiceRecordingResult,
    transcription As VoiceTranscriptionResult,
    hint As VoiceRoutingHint,
    repos As IReadOnlyList(Of VoiceRepoHintSource),
    defaultProjectKey As String) As VoiceReviewCardResult

''' <summary>
''' Reusable coordinator exposing two distinct voice dictation modes:
'''   1) CaptureTaskAsync: overlay -> routing hints -> review card -> VoiceTaskSubmissionService (loops on Create &amp; Record Next).
'''   2) DictateInlineTextAsync: overlay only -> returns verbatim transcript + preserved audio path WITHOUT creating a ticket.
''' </summary>
Public Class VoiceDictationCoordinator
    Private Shared ReadOnly InstanceLock As New Object()
    Private Shared _defaultInstance As VoiceDictationCoordinator

    Private ReadOnly _busyLock As New Object()
    Private _isBusy As Boolean = False

    Private ReadOnly _overlayRunner As VoiceOverlayRunner
    Private ReadOnly _reviewRunner As VoiceReviewRunner
    Private ReadOnly _settingsLoader As Func(Of VoiceSettingsData)
    Private ReadOnly _reposLoader As Func(Of List(Of VoiceRepoHintSource))
    Private ReadOnly _submissionService As VoiceTaskSubmissionService
    Private ReadOnly _recorderFactory As Func(Of IVoiceAudioRecorder)
    Private ReadOnly _transcriptionEngineFactory As Func(Of IVoiceTranscriptionEngine)
    Private ReadOnly _previewPlayerFactory As Func(Of IVoiceAudioPreviewPlayer)

    ''' <summary>
    ''' Optional hook invoked for Open in New Spec.. and Type Instead handoffs. When unset, opens FormNewSpec
    ''' via its existing constructor and ApplyFailurePrefill so standalone usage remains unblocked.
    ''' </summary>
    Public Property OpenNewSpecHandler As Action(Of IWin32Window, VoiceNewSpecHandoff) = Nothing

    ''' <summary>Optional notification invoked each time a Draft task is successfully filed.</summary>
    Public Property OnTaskFiled As Action(Of VoiceTaskSubmissionResult) = Nothing

    Public Shared ReadOnly Property DefaultInstance As VoiceDictationCoordinator
        Get
            SyncLock InstanceLock
                If _defaultInstance Is Nothing Then
                    _defaultInstance = New VoiceDictationCoordinator()
                End If
                Return _defaultInstance
            End SyncLock
        End Get
    End Property

    Public ReadOnly Property IsBusy As Boolean
        Get
            SyncLock _busyLock
                Return _isBusy
            End SyncLock
        End Get
    End Property

    Public Sub New()
        Me.New(Nothing, Nothing, Nothing, Nothing, Nothing, Nothing, Nothing, Nothing)
    End Sub

    Public Sub New(
        Optional overlayRunner As VoiceOverlayRunner = Nothing,
        Optional reviewRunner As VoiceReviewRunner = Nothing,
        Optional settingsLoader As Func(Of VoiceSettingsData) = Nothing,
        Optional reposLoader As Func(Of List(Of VoiceRepoHintSource)) = Nothing,
        Optional submissionService As VoiceTaskSubmissionService = Nothing,
        Optional recorderFactory As Func(Of IVoiceAudioRecorder) = Nothing,
        Optional transcriptionEngineFactory As Func(Of IVoiceTranscriptionEngine) = Nothing,
        Optional previewPlayerFactory As Func(Of IVoiceAudioPreviewPlayer) = Nothing)

        _overlayRunner = overlayRunner
        _reviewRunner = reviewRunner
        _settingsLoader = settingsLoader
        _reposLoader = reposLoader
        _submissionService = If(submissionService, New VoiceTaskSubmissionService())
        _recorderFactory = recorderFactory
        _transcriptionEngineFactory = transcriptionEngineFactory
        _previewPlayerFactory = previewPlayerFactory
    End Sub

    ''' <summary>
    ''' Full PC task-capture flow: recording overlay -> routing hints -> review card -> Draft submission.
    ''' Loops immediately for back-to-back dictation when the owner selects Create &amp; Record Next.
    ''' </summary>
    Public Function CaptureTaskAsync(
        owner As IWin32Window,
        Optional defaultProjectKey As String = "",
        Optional lockProjectKey As Boolean = False) As Task(Of VoiceTaskCaptureSessionResult)

        Dim session As New VoiceTaskCaptureSessionResult()
        If Not TryBeginSession() Then
            session.ErrorMessage = "Another voice recording session is already active."
            Return Task.FromResult(session)
        End If

        Try
            Dim settings = LoadEffectiveSettings()
            Dim repos = LoadEffectiveRepos()
            Dim safeDefaultProj = If(defaultProjectKey, "").Trim()

            Do
                Dim overlayRes = RunOverlay(owner, settings, inlineMode:=False)
                If overlayRes Is Nothing OrElse overlayRes.Outcome = VoiceOverlayOutcome.Cancelled Then
                    If Not session.AnyTaskFiled Then session.Cancelled = True
                    Exit Do
                End If

                If overlayRes.Outcome = VoiceOverlayOutcome.Failed Then
                    session.ErrorMessage = If(overlayRes.ErrorMessage, "Voice recording failed.")
                    Exit Do
                End If

                If overlayRes.Outcome = VoiceOverlayOutcome.TypeInstead Then
                    Dim fallbackHandoff As New VoiceNewSpecHandoff With {
                        .ProjectKey = safeDefaultProj,
                        .FromTypeInstead = True
                    }
                    session.FellBackToTyping = True
                    session.NewSpecHandoff = fallbackHandoff
                    DispatchOpenNewSpec(owner, fallbackHandoff)
                    Exit Do
                End If

                ' Completed capture: preserve original WAV and compute deterministic routing hints.
                Dim preservedWav = overlayRes.PreservedAudioPath
                Dim verbatimText = If(overlayRes.Transcription IsNot Nothing, overlayRes.Transcription.VerbatimText, "")
                Dim overrideKey = If(lockProjectKey, safeDefaultProj, "")
                Dim hint = VoiceRoutingHintAnalyzer.Analyze(verbatimText, repos, overrideKey)

                Dim reviewRes = RunReview(owner, overlayRes.Recording, overlayRes.Transcription, hint, repos, safeDefaultProj)
                If reviewRes Is Nothing OrElse reviewRes.Action = VoiceReviewAction.Cancel Then
                    If Not session.AnyTaskFiled Then session.Cancelled = True
                    Exit Do
                End If

                If reviewRes.Action = VoiceReviewAction.OpenInNewSpec Then
                    Dim handoff As New VoiceNewSpecHandoff With {
                        .ProjectKey = If(reviewRes.SelectedProjectKey, safeDefaultProj),
                        .TaskType = reviewRes.SelectedTaskType,
                        .Pin = reviewRes.PinToTop,
                        .TranscriptText = If(reviewRes.EditedTranscript, verbatimText),
                        .AudioPath = If(Not String.IsNullOrWhiteSpace(reviewRes.WavPath), reviewRes.WavPath, preservedWav),
                        .ExtraAttachments = If(reviewRes.ExtraAttachments, New List(Of String)()),
                        .FromTypeInstead = False
                    }
                    session.OpenedInNewSpec = True
                    session.NewSpecHandoff = handoff
                    DispatchOpenNewSpec(owner, handoff)
                    Exit Do
                End If

                If reviewRes.SubmissionResult IsNot Nothing AndAlso reviewRes.SubmissionResult.Succeeded Then
                    session.FiledTasks.Add(reviewRes.SubmissionResult)
                    OnTaskFiled?.Invoke(reviewRes.SubmissionResult)
                End If

                If reviewRes.Action = VoiceReviewAction.CreateAndRecordNext Then
                    Continue Do
                End If

                Exit Do
            Loop
        Finally
            EndSession()
        End Try

        Return Task.FromResult(session)
    End Function

    ''' <summary>
    ''' Inline dictation mode: runs the recording overlay ONLY and returns the verbatim transcript plus the
    ''' preserved audio path directly to the caller WITHOUT creating a separate unrelated ticket.
    ''' </summary>
    Public Function DictateInlineTextAsync(
        owner As IWin32Window,
        Optional existingText As String = "",
        Optional onAudioCaptured As Action(Of String) = Nothing) As Task(Of VoiceInlineDictationResult)

        Dim safeExisting = If(existingText, "")
        Dim output As New VoiceInlineDictationResult With {
            .CombinedText = safeExisting
        }

        If Not TryBeginSession() Then
            output.ErrorMessage = "Another voice recording session is already active."
            Return Task.FromResult(output)
        End If

        Try
            Dim settings = LoadEffectiveSettings()
            Dim overlayRes = RunOverlay(owner, settings, inlineMode:=True)
            If overlayRes Is Nothing OrElse overlayRes.Outcome = VoiceOverlayOutcome.Cancelled Then
                output.Cancelled = True
                Return Task.FromResult(output)
            End If

            output.MicDiagnostic = overlayRes.MicDiagnostic
            output.SelectedLanguage = overlayRes.SelectedLanguage

            If overlayRes.Outcome = VoiceOverlayOutcome.TypeInstead Then
                output.FellBackToTyping = True
                Return Task.FromResult(output)
            End If

            If overlayRes.Outcome = VoiceOverlayOutcome.Failed Then
                output.ErrorMessage = If(overlayRes.ErrorMessage, "Voice dictation failed.")
                Return Task.FromResult(output)
            End If

            Dim preservedWav = overlayRes.PreservedAudioPath
            Dim verbatimText = If(overlayRes.Transcription IsNot Nothing, If(overlayRes.Transcription.VerbatimText, ""), "")

            output.Succeeded = True
            output.VerbatimText = verbatimText
            output.CombinedText = MergeInlineText(safeExisting, verbatimText)
            output.PreservedAudioPath = preservedWav
            output.DurationSeconds = If(overlayRes.Recording IsNot Nothing, overlayRes.Recording.DurationSeconds, 0.0)
            output.WarningMessage = If(overlayRes.Transcription IsNot Nothing, If(overlayRes.Transcription.WarningMessage, ""), "")
            output.ErrorMessage = If(overlayRes.Transcription IsNot Nothing, If(overlayRes.Transcription.ErrorMessage, ""), "")

            If preservedWav.Length > 0 Then
                onAudioCaptured?.Invoke(preservedWav)
            End If
        Finally
            EndSession()
        End Try

        Return Task.FromResult(output)
    End Function

    Private Function RunOverlay(owner As IWin32Window, settings As VoiceSettingsData, inlineMode As Boolean) As VoiceOverlayResult
        If _overlayRunner IsNot Nothing Then
            Return _overlayRunner(owner, settings, inlineMode)
        End If

        Dim recorder = If(_recorderFactory IsNot Nothing, _recorderFactory(), Nothing)
        Dim engine = If(_transcriptionEngineFactory IsNot Nothing, _transcriptionEngineFactory(), Nothing)
        Using dlg As New FormVoiceRecorderOverlay(recorder, engine, settings, inlineMode)
            If owner IsNot Nothing Then
                dlg.ShowDialog(owner)
            Else
                dlg.ShowDialog()
            End If
            Return dlg.Result
        End Using
    End Function

    Private Function RunReview(
        owner As IWin32Window,
        recording As VoiceRecordingResult,
        transcription As VoiceTranscriptionResult,
        hint As VoiceRoutingHint,
        repos As IReadOnlyList(Of VoiceRepoHintSource),
        defaultProjectKey As String) As VoiceReviewCardResult

        If _reviewRunner IsNot Nothing Then
            Return _reviewRunner(owner, recording, transcription, hint, repos, defaultProjectKey)
        End If

        Dim player = If(_previewPlayerFactory IsNot Nothing, _previewPlayerFactory(), Nothing)
        Using dlg As New FormVoiceReviewCard(recording, transcription, hint, repos, _submissionService, player, defaultProjectKey)
            If owner IsNot Nothing Then
                dlg.ShowDialog(owner)
            Else
                dlg.ShowDialog()
            End If
            Return dlg.Result
        End Using
    End Function

    Private Sub DispatchOpenNewSpec(owner As IWin32Window, handoff As VoiceNewSpecHandoff)
        If OpenNewSpecHandler IsNot Nothing Then
            OpenNewSpecHandler.Invoke(owner, handoff)
            Return
        End If

        Dim dlg As New FormNewSpec(If(handoff IsNot Nothing, handoff.ProjectKey, ""))
        If handoff IsNot Nothing Then
            dlg.PrefillFromVoice(
                handoff.ProjectKey,
                handoff.TaskType,
                handoff.Pin,
                handoff.TranscriptText,
                handoff.AudioPath,
                handoff.ExtraAttachments)
        End If
        If owner IsNot Nothing Then
            dlg.Show(owner)
        Else
            dlg.Show()
        End If
    End Sub

    Private Function LoadEffectiveSettings() As VoiceSettingsData
        If _settingsLoader IsNot Nothing Then
            Dim loaded = _settingsLoader()
            If loaded IsNot Nothing Then Return loaded
        End If
        Return VoiceSettingsStore.Load()
    End Function

    Private Function LoadEffectiveRepos() As List(Of VoiceRepoHintSource)
        If _reposLoader IsNot Nothing Then
            Dim loaded = _reposLoader()
            If loaded IsNot Nothing Then Return loaded
        End If
        Return LoadRoutingRepos()
    End Function

    Private Function TryBeginSession() As Boolean
        SyncLock _busyLock
            If _isBusy Then Return False
            _isBusy = True
            Return True
        End SyncLock
    End Function

    Private Sub EndSession()
        SyncLock _busyLock
            _isBusy = False
        End SyncLock
    End Sub

    ''' <summary>
    ''' Appends spokenText to existingText while preserving both verbatim (never altering spoken wording).
    ''' </summary>
    Public Shared Function MergeInlineText(existingText As String, spokenText As String) As String
        Dim existing = If(existingText, "")
        Dim spoken = If(spokenText, "")
        If String.IsNullOrEmpty(spoken) Then Return existing
        If String.IsNullOrEmpty(existing) Then Return spoken
        If existing.EndsWith(vbLf, StringComparison.Ordinal) OrElse existing.EndsWith(" ", StringComparison.Ordinal) Then
            Return existing & spoken
        End If
        Return existing & Environment.NewLine & spoken
    End Function

    ''' <summary>
    ''' Loads registered repositories for voice routing hints from repos.json with safe fallback to PortfolioState.GetRepos().
    ''' </summary>
    Public Shared Function LoadRoutingRepos() As List(Of VoiceRepoHintSource)
        Try
            Dim reposJsonPath = PortfolioState.GetReposJsonPath()
            If File.Exists(reposJsonPath) Then
                Dim json = FileDoCli.ReadAllText(reposJsonPath)
                Dim parsed = VoiceRoutingHintAnalyzer.ParseRegistry(json, AddressOf VoiceRoutingHintAnalyzer.ReadOriginSlug)
                If parsed.Count > 0 Then Return parsed
            End If
        Catch
        End Try

        Dim fallback As New List(Of VoiceRepoHintSource)()
        Try
            For Each repo In PortfolioState.GetRepos()
                If repo Is Nothing Then Continue For
                fallback.Add(New VoiceRepoHintSource With {
                    .Key = repo.Key,
                    .Folder = If(Not String.IsNullOrWhiteSpace(repo.Path), Path.GetFileName(repo.Path.TrimEnd("\"c, "/"c)), ""),
                    .Slug = VoiceRoutingHintAnalyzer.ReadOriginSlug(repo.Path),
                    .Enabled = repo.Enabled,
                    .IsCanonHome = String.Equals(repo.Role, "canon-home", StringComparison.Ordinal)
                })
            Next
        Catch
        End Try
        Return fallback
    End Function
End Class
