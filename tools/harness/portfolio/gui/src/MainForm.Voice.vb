Option Explicit On
Option Strict On

' Wires VoiceDictationCoordinator, desktop surface hooks, VoiceRemarksRegistry,
' FormVoiceSettings, and configurable in-app / optional global dictation hotkeys into MainForm.
Partial Class MainForm
    Private _voiceHotkeyManager As VoiceHotkeyManager = Nothing
    Private _sessionVoiceHandler As SessionVoiceInputHook = Nothing
    Private _paletteSearchVoiceHandler As PaletteVoiceSearchHandler = Nothing
    Private _paletteDictateVoiceHandler As PaletteVoiceDictateTaskHandler = Nothing
    Private _remarksVoiceHandler As VoiceRemarksDictationHandler = Nothing
    Private _voiceHooksInitialized As Boolean = False

    Private Sub InitializeVoiceHooks()
        If _voiceHooksInitialized Then Return
        _voiceHooksInitialized = True

        _sessionVoiceHandler = AddressOf HandleSessionVoiceInputAsync
        _paletteSearchVoiceHandler = AddressOf HandlePaletteSearchVoiceAsync
        _paletteDictateVoiceHandler = AddressOf HandlePaletteDictateTaskAsync
        _remarksVoiceHandler = AddressOf HandleRemarksVoiceInputAsync

        ProjectWorkspaceHooks.RegisterVoiceTaskHandler(AddressOf OnProjectWorkspaceVoiceTask)
        SessionVoiceInputRegistry.Register(_sessionVoiceHandler)
        PaletteVoiceHooks.RegisterSearchByVoice(_paletteSearchVoiceHandler)
        PaletteVoiceHooks.RegisterDictateNewTask(_paletteDictateVoiceHandler)
        VoiceRemarksRegistry.Register(_remarksVoiceHandler)

        VoiceDictationCoordinator.DefaultInstance.OpenNewSpecHandler = AddressOf OpenNewSpecFromVoice
        VoiceDictationCoordinator.DefaultInstance.OnTaskFiled = AddressOf OnVoiceTaskFiled

        _windowManager.DictationHotkeySpecProvider = AddressOf GetEffectiveVoiceHotkeySpec
        _windowManager.DictationHotkeyHandler = AddressOf OnWindowDictationHotkey
    End Sub

    Private Sub InitializeVoiceHotkeys(state As UiStateData)
        If _voiceHotkeyManager Is Nothing Then
            _voiceHotkeyManager = New VoiceHotkeyManager()
            AddHandler _voiceHotkeyManager.GlobalHotkeyPressed, AddressOf OnGlobalVoiceHotkeyPressed
        End If

        Dim globalEnabled = If(state IsNot Nothing, state.VoiceGlobalHotkeyEnabled, False)
        Dim hotkeySpec = VoiceHotkeyManager.NormalizeHotkeySpec(If(state IsNot Nothing, state.VoiceHotkeySpec, VoiceHotkeyManager.DefaultHotkeySpec))
        ApplyVoiceHotkeySettings(globalEnabled, hotkeySpec)
    End Sub

    Private Sub DisposeVoiceIntegration()
        If _voiceHooksInitialized Then
            _voiceHooksInitialized = False
            ProjectWorkspaceHooks.RegisterVoiceTaskHandler(Nothing)
            If _sessionVoiceHandler IsNot Nothing Then
                SessionVoiceInputRegistry.Unregister(_sessionVoiceHandler)
                _sessionVoiceHandler = Nothing
            End If
            If _paletteSearchVoiceHandler IsNot Nothing Then
                PaletteVoiceHooks.UnregisterSearchByVoice(_paletteSearchVoiceHandler)
                _paletteSearchVoiceHandler = Nothing
            End If
            If _paletteDictateVoiceHandler IsNot Nothing Then
                PaletteVoiceHooks.UnregisterDictateNewTask(_paletteDictateVoiceHandler)
                _paletteDictateVoiceHandler = Nothing
            End If
            If _remarksVoiceHandler IsNot Nothing Then
                VoiceRemarksRegistry.Unregister(_remarksVoiceHandler)
                _remarksVoiceHandler = Nothing
            End If

            VoiceDictationCoordinator.DefaultInstance.OpenNewSpecHandler = Nothing
            VoiceDictationCoordinator.DefaultInstance.OnTaskFiled = Nothing

            If _windowManager IsNot Nothing Then
                _windowManager.DictationHotkeySpecProvider = Nothing
                _windowManager.DictationHotkeyHandler = Nothing
            End If
        End If

        If _voiceHotkeyManager IsNot Nothing Then
            RemoveHandler _voiceHotkeyManager.GlobalHotkeyPressed, AddressOf OnGlobalVoiceHotkeyPressed
            _voiceHotkeyManager.Dispose()
            _voiceHotkeyManager = Nothing
        End If
    End Sub

    Private Function GetEffectiveVoiceHotkeySpec() As String
        Dim raw = If(_savedState IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(_savedState.VoiceHotkeySpec),
                     _savedState.VoiceHotkeySpec,
                     VoiceHotkeyManager.DefaultHotkeySpec)
        Return VoiceHotkeyManager.NormalizeHotkeySpec(raw)
    End Function

    Private Sub OnProjectWorkspaceVoiceTask(ownerForm As Form, repo As RepoInfo, selectedTicket As ProjectTicketRow)
        If IsDisposed Then Return
        Dim targetOwner = If(ownerForm IsNot Nothing AndAlso Not ownerForm.IsDisposed, ownerForm, Me)
        Dim projectKey = If(repo IsNot Nothing, repo.Key, "")
        StartVoiceTaskDictation(targetOwner, projectKey)
    End Sub

    Private Sub OnTrayDictateVoiceTask()
        If IsDisposed Then Return
        RestoreFromTray()
        StartVoiceTaskDictation(Me, SelectedRepoKey())
    End Sub

    ' Returns VerbatimText (not CombinedText) because FormSessionLaunch appends the returned string to txtPrompt.
    Private Async Function HandleSessionVoiceInputAsync(owner As IWin32Window, existingPrompt As String) As Task(Of String)
        If IsDisposed Then Return ""
        Dim res = Await VoiceDictationCoordinator.DefaultInstance.DictateInlineTextAsync(owner, existingPrompt)
        If IsDisposed Then Return ""
        If res IsNot Nothing AndAlso res.Succeeded Then
            Return If(res.VerbatimText, "")
        End If
        Return ""
    End Function

    ' Returns VerbatimText so FormCommandPalette updates txtSearch cleanly without duplicating existing query text.
    Private Async Function HandlePaletteSearchVoiceAsync(owner As IWin32Window, existingQuery As String) As Task(Of String)
        If IsDisposed Then Return ""
        Dim res = Await VoiceDictationCoordinator.DefaultInstance.DictateInlineTextAsync(owner, existingQuery)
        If IsDisposed Then Return ""
        If res IsNot Nothing AndAlso res.Succeeded Then
            Return If(res.VerbatimText, "")
        End If
        Return ""
    End Function

    Private Async Function HandlePaletteDictateTaskAsync(owner As IWin32Window, defaultRepoKey As String, defaultTicketId As String) As Task(Of Boolean)
        If IsDisposed Then Return False
        Dim res = Await VoiceDictationCoordinator.DefaultInstance.CaptureTaskAsync(owner, defaultRepoKey, lockProjectKey:=False)
        If IsDisposed Then Return False
        Return res IsNot Nothing AndAlso (res.AnyTaskFiled OrElse res.OpenedInNewSpec)
    End Function

    ' Inline remarks dictation for Quiz/Approval surfaces (CANONR-0937). Never creates a separate ticket.
    Private Async Function HandleRemarksVoiceInputAsync(owner As IWin32Window, request As VoiceRemarksRequest) As Task(Of VoiceRemarksResult)
        Dim existing = If(request IsNot Nothing AndAlso request.ExistingText IsNot Nothing, request.ExistingText, "")
        If IsDisposed Then
            Return New VoiceRemarksResult With {
                .Cancelled = True,
                .CombinedText = existing
            }
        End If

        Dim res = Await VoiceDictationCoordinator.DefaultInstance.DictateInlineTextAsync(owner, existing)
        If IsDisposed Then
            Return New VoiceRemarksResult With {
                .Cancelled = True,
                .CombinedText = existing
            }
        End If

        If res Is Nothing Then
            Return New VoiceRemarksResult With {
                .Cancelled = True,
                .CombinedText = existing
            }
        End If

        Return New VoiceRemarksResult With {
            .Succeeded = res.Succeeded,
            .Cancelled = res.Cancelled,
            .FellBackToTyping = res.FellBackToTyping,
            .VerbatimText = If(res.VerbatimText, ""),
            .CombinedText = If(res.CombinedText, existing),
            .PreservedAudioPath = If(res.PreservedAudioPath, ""),
            .ErrorMessage = If(res.ErrorMessage, ""),
            .MicDiagnostic = res.MicDiagnostic
        }
    End Function

    Private Async Sub StartVoiceTaskDictation(owner As Form, defaultProjectKey As String)
        If IsDisposed Then Return
        Dim targetOwner = If(owner IsNot Nothing AndAlso Not owner.IsDisposed, owner, Me)
        Try
            Dim session = Await VoiceDictationCoordinator.DefaultInstance.CaptureTaskAsync(targetOwner, defaultProjectKey)
            If IsDisposed Then Return
            If session IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(session.ErrorMessage) Then
                LogConsole($"Voice dictation: {session.ErrorMessage}")
            End If
        Catch ex As Exception
            If IsDisposed Then Return
            LogConsole($"Voice dictation failed: {ex.Message}")
        End Try
    End Sub

    Private Sub OnVoiceTaskFiled(res As VoiceTaskSubmissionResult)
        If IsDisposed OrElse res Is Nothing Then Return
        Dim summary = If(Not String.IsNullOrWhiteSpace(res.DraftedPair),
                         $"Voice task drafted: {res.DraftedPair} ({res.Message})",
                         res.Message)
        If Not String.IsNullOrWhiteSpace(summary) Then LogConsole(summary)
        RefreshAll()
        RefreshInboxAsync(force:=False)
        RefreshWalkAsync(force:=True)
    End Sub

    Private Sub OpenNewSpecFromVoice(owner As IWin32Window, handoff As VoiceNewSpecHandoff)
        If IsDisposed Then Return
        Dim projKey = If(handoff IsNot Nothing, If(handoff.ProjectKey, "").Trim(), "")
        Dim inst = If(projKey.Length > 0, "project:" & projKey, "")
        Dim applyPrefill = Sub(form As FormNewSpec)
                               If form Is Nothing OrElse form.IsDisposed OrElse handoff Is Nothing Then Return
                               form.PrefillFromVoice(
                                   handoff.ProjectKey,
                                   handoff.TaskType,
                                   handoff.Pin,
                                   handoff.TranscriptText,
                                   handoff.AudioPath,
                                   handoff.ExtraAttachments)
                           End Sub
        _windowManager.OpenOrFocus(Of FormNewSpec)(
            WindowManager.KindNewSpec,
            inst,
            onCreated:=applyPrefill,
            onFocused:=applyPrefill)
    End Sub

    Private Sub OnWindowDictationHotkey(sourceForm As Form, windowKind As String, instanceKey As String)
        If IsDisposed Then Return
        If TypeOf sourceForm Is FormNewSpec Then
            DirectCast(sourceForm, FormNewSpec).TriggerVoiceDictation()
            Return
        End If
        If String.Equals(windowKind, WindowManager.KindProjectWorkspace, StringComparison.OrdinalIgnoreCase) AndAlso
           Not String.IsNullOrWhiteSpace(instanceKey) Then
            StartVoiceTaskDictation(sourceForm, instanceKey)
            Return
        End If
        StartVoiceTaskDictation(If(sourceForm IsNot Nothing AndAlso Not sourceForm.IsDisposed, sourceForm, Me), SelectedRepoKey())
    End Sub

    Private Sub OnGlobalVoiceHotkeyPressed(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        Dim launch = Sub()
                         If IsDisposed Then Return
                         RestoreFromTray()
                         StartVoiceTaskDictation(Me, SelectedRepoKey())
                     End Sub
        If Me.IsHandleCreated AndAlso Me.InvokeRequired Then
            Try
                Me.BeginInvoke(launch)
            Catch
            End Try
        Else
            launch()
        End If
    End Sub

    Private Sub BtnVoiceSettings_Click(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        _windowManager.OpenOrFocus(Of FormVoiceSettings)(WindowManager.KindVoiceSettings)
    End Sub

    Private Sub OnVoiceSettingsSaved(sender As Object, e As VoiceSettingsSavedEventArgs)
        If IsDisposed OrElse e Is Nothing Then Return
        If _savedState Is Nothing Then _savedState = New UiStateData()
        _savedState.VoiceGlobalHotkeyEnabled = e.GlobalHotkeyEnabled
        _savedState.VoiceHotkeySpec = VoiceHotkeyManager.NormalizeHotkeySpec(e.HotkeySpec)
        UiState.Save(_savedState)

        Dim regResult = ApplyVoiceHotkeySettings(_savedState.VoiceGlobalHotkeyEnabled, _savedState.VoiceHotkeySpec)
        Dim settingsForm = _windowManager.GetWindow(Of FormVoiceSettings)(WindowManager.KindVoiceSettings)
        If settingsForm IsNot Nothing AndAlso Not settingsForm.IsDisposed AndAlso regResult IsNot Nothing Then
            settingsForm.SetHotkeyStatusMessage(regResult.Message, isConflict:=Not regResult.Succeeded)
        End If
    End Sub

    Private Function ApplyVoiceHotkeySettings(globalEnabled As Boolean, hotkeySpec As String) As VoiceHotkeyRegistrationResult
        Dim normalized = VoiceHotkeyManager.NormalizeHotkeySpec(hotkeySpec)
        If btnDictateTask IsNot Nothing AndAlso tipMain IsNot Nothing Then
            tipMain.SetToolTip(btnDictateTask, $"Dictate a new task by voice with review card and attached audio ({normalized})")
        End If
        If _voiceHotkeyManager Is Nothing Then Return Nothing

        Dim res = _voiceHotkeyManager.Configure(globalEnabled, normalized)
        If Not res.Succeeded AndAlso Not String.IsNullOrWhiteSpace(res.Message) Then
            LogConsole($"Voice hotkey: {res.Message}")
        ElseIf res.GlobalRegistered Then
            LogConsole($"Voice hotkey: {res.Message}")
        End If
        Return res
    End Function
End Class
