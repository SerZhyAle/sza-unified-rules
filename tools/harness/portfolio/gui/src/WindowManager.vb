Option Explicit On
Option Strict On

''' <summary>
''' Optional hook for managed PQShell windows that persist custom layout state beyond bounds and monitor.
''' </summary>
Public Interface IManagedWindowLayout
    Sub ApplyWindowLayout(layout As WindowLayoutData)
    Sub CaptureWindowLayout(layout As WindowLayoutData)
End Interface

''' <summary>
''' Read-only snapshot entry describing an open window tracked by WindowManager.
''' </summary>
Public Class ManagedWindowInfo
    Public ReadOnly Property Key As String
    Public ReadOnly Property WindowKind As String
    Public ReadOnly Property InstanceKey As String
    Public ReadOnly Property Form As Form

    Public Sub New(key As String, windowKind As String, instanceKey As String, form As Form)
        Me.Key = key
        Me.WindowKind = windowKind
        Me.InstanceKey = instanceKey
        Me.Form = form
    End Sub
End Class

''' <summary>
''' Central coordinator for modeless PQShell secondary windows keyed by (windowKind, instanceKey).
''' Tracks open forms, enforces single-instance-per-key focusing, cleans up on FormClosed,
''' and coordinates persistent layout restore/save through WindowLayoutStore and UiState.
''' </summary>
Public Class WindowManager
    Public Const KindNewSpec As String = "new-spec"
    Public Const KindDailyReport As String = "daily-report"
    Public Const KindOpenProblems As String = "open-problems"
    Public Const KindDryRunPreview As String = "dry-run-preview"
    Public Const KindDoctor As String = "doctor"
    Public Const KindProviders As String = "providers"
    Public Const KindRegister As String = "register"
    Public Const KindProviderLimits As String = "provider-limits"
    Public Const KindPanelProjects As String = "panel-projects"
    Public Const KindPanelQueue As String = "panel-queue"
    Public Const KindPanelReleases As String = "panel-releases"
    Public Const KindPanelWorkers As String = "panel-workers"
    Public Const KindPanelPasses As String = "panel-passes"
    Public Const KindProjectWorkspace As String = "ProjectWorkspace"
    Public Const KindSessions As String = "sessions"
    Public Const KindBuildLauncher As String = "build-launcher"
    Public Const KindCommandPalette As String = "command-palette"

    Private Const WmKeyDown As Integer = &H100

    Private NotInheritable Class PaletteShortcutMessageFilter
        Implements IMessageFilter

        Private ReadOnly _manager As WindowManager

        Public Sub New(manager As WindowManager)
            _manager = manager
        End Sub

        Public Function PreFilterMessage(ByRef m As Message) As Boolean Implements IMessageFilter.PreFilterMessage
            If m.Msg <> WmKeyDown Then Return False
            Dim keyCode = CType(m.WParam.ToInt32(), Keys) And Keys.KeyCode
            If Not IsCommandPaletteShortcut(keyCode, Control.ModifierKeys) Then Return False
            Return _manager.HandlePaletteShortcutMessage(m.HWnd)
        End Function
    End Class
    Public Const KindVoiceSettings As String = "voice-settings"

    Private Class ManagedWindowRecord
        Public Key As String = ""
        Public WindowKind As String = ""
        Public InstanceKey As String = ""
        Public Form As Form
        Public ClosingHandler As FormClosingEventHandler
        Public ClosedHandler As FormClosedEventHandler
        Public KeyDownHandler As KeyEventHandler
        Public PersistLayout As Boolean = True
    End Class

    Private ReadOnly _ownerForm As Form
    Private ReadOnly _selectionBus As SelectionLinkBus
    Private ReadOnly _factories As New Dictionary(Of String, Func(Of String, Form))(StringComparer.OrdinalIgnoreCase)
    Private ReadOnly _windows As New Dictionary(Of String, ManagedWindowRecord)(StringComparer.OrdinalIgnoreCase)
    Private _isClosingAll As Boolean = False
    Private _paletteFilter As PaletteShortcutMessageFilter = Nothing
    Private _paletteShortcutHandler As Action(Of Form) = Nothing
    Private _paletteShortcutPending As Boolean = False

    Public Property DictationHotkeySpecProvider As Func(Of String) = Nothing
    Public Property DictationHotkeyHandler As Action(Of Form, String, String) = Nothing

    Public Event WindowOpened As EventHandler(Of ManagedWindowInfo)
    Public Event WindowClosed As EventHandler(Of ManagedWindowInfo)

    Public ReadOnly Property SelectionBus As SelectionLinkBus
        Get
            Return _selectionBus
        End Get
    End Property

    Public Sub New(Optional ownerForm As Form = Nothing, Optional selectionBus As SelectionLinkBus = Nothing)
        _ownerForm = ownerForm
        _selectionBus = If(selectionBus, New SelectionLinkBus())
    End Sub

    Public Shared Function BuildKey(windowKind As String, Optional instanceKey As String = "") As String
        Return WindowLayoutStore.BuildKey(windowKind, instanceKey)
    End Function

    ''' <summary>
    ''' Matches Ctrl+K and Ctrl+Shift+P only; explicitly ignores plain Ctrl+P and Ctrl+Alt+P.
    ''' </summary>
    Public Shared Function IsCommandPaletteShortcut(keyCode As Keys, modifiers As Keys) As Boolean
        If keyCode = Keys.K AndAlso modifiers = Keys.Control Then Return True
        If keyCode = Keys.P AndAlso modifiers = (Keys.Control Or Keys.Shift) Then Return True
        Return False
    End Function

    ''' <summary>
    ''' Installs an application-level IMessageFilter so Ctrl+K or Ctrl+Shift+P opens the
    ''' Command Palette from MainForm or any open secondary PQShell window.
    ''' </summary>
    Public Sub RegisterPaletteShortcut(handler As Action(Of Form))
        If handler Is Nothing Then Throw New ArgumentNullException(NameOf(handler))
        _paletteShortcutHandler = handler
        If _paletteFilter Is Nothing Then
            _paletteFilter = New PaletteShortcutMessageFilter(Me)
            Application.AddMessageFilter(_paletteFilter)
        End If
    End Sub

    ''' <summary>
    ''' Removes the application-level Command Palette shortcut filter. Safe to call repeatedly.
    ''' </summary>
    Public Sub UnregisterPaletteShortcut()
        If _paletteFilter IsNot Nothing Then
            Try
                Application.RemoveMessageFilter(_paletteFilter)
            Catch
            End Try
            _paletteFilter = Nothing
        End If
        _paletteShortcutHandler = Nothing
        _paletteShortcutPending = False
    End Sub

    ''' <summary>
    ''' Resolves the active PQShell window for a keyboard message, accepting MainForm,
    ''' tracked secondary windows, and forms owned by them.
    ''' </summary>
    Public Function ResolveActiveShellWindow(Optional messageHwnd As IntPtr = Nothing) As Form
        Dim candidate As Form = Nothing
        If messageHwnd <> IntPtr.Zero Then
            Dim ctrl = Control.FromHandle(messageHwnd)
            If ctrl IsNot Nothing Then
                candidate = ctrl.FindForm()
            End If
        End If
        If candidate Is Nothing Then
            candidate = Form.ActiveForm
        End If
        If candidate Is Nothing OrElse candidate.IsDisposed Then Return Nothing

        If _ownerForm IsNot Nothing AndAlso Not _ownerForm.IsDisposed AndAlso Object.ReferenceEquals(candidate, _ownerForm) Then
            Return candidate
        End If

        If TypeOf candidate Is FormCommandPalette OrElse TypeOf candidate Is FormSkillLaunchCard Then
            If IsOwnedByShell(candidate) Then Return candidate
        End If

        For Each rec In _windows.Values
            If rec IsNot Nothing AndAlso rec.Form IsNot Nothing AndAlso Not rec.Form.IsDisposed Then
                If Object.ReferenceEquals(candidate, rec.Form) Then
                    Return candidate
                End If
            End If
        Next

        If IsOwnedByShell(candidate) Then Return candidate
        Return Nothing
    End Function

    Private Function IsOwnedByShell(candidate As Form) As Boolean
        Dim current = candidate
        Dim guard As Integer = 0
        While current IsNot Nothing AndAlso guard < 8
            guard += 1
            If _ownerForm IsNot Nothing AndAlso Not _ownerForm.IsDisposed AndAlso Object.ReferenceEquals(current, _ownerForm) Then
                Return True
            End If
            For Each rec In _windows.Values
                If rec IsNot Nothing AndAlso rec.Form IsNot Nothing AndAlso Not rec.Form.IsDisposed Then
                    If Object.ReferenceEquals(current, rec.Form) Then Return True
                End If
            Next
            current = current.Owner
        End While
        Return False
    End Function

    Private Function HandlePaletteShortcutMessage(messageHwnd As IntPtr) As Boolean
        If _paletteShortcutHandler Is Nothing Then Return False
        Dim active = ResolveActiveShellWindow(messageHwnd)
        If active Is Nothing Then Return False

        Dim openPalette = TryCast(active, FormCommandPalette)
        If openPalette IsNot Nothing Then
            openPalette.ResetAndFocus()
            Return True
        End If

        If TypeOf active Is FormSkillLaunchCard Then
            Return False
        End If

        If _paletteShortcutPending Then Return True
        _paletteShortcutPending = True

        Dim handler = _paletteShortcutHandler
        Dim target = active
        Dim dispatch = Sub()
                           Try
                               If target IsNot Nothing AndAlso Not target.IsDisposed Then
                                   handler(target)
                               ElseIf _ownerForm IsNot Nothing AndAlso Not _ownerForm.IsDisposed Then
                                   handler(_ownerForm)
                               End If
                           Finally
                               _paletteShortcutPending = False
                           End Try
                       End Sub

        Dim host = If(_ownerForm IsNot Nothing AndAlso Not _ownerForm.IsDisposed AndAlso _ownerForm.IsHandleCreated, _ownerForm, target)
        If host IsNot Nothing AndAlso Not host.IsDisposed AndAlso host.IsHandleCreated Then
            Try
                host.BeginInvoke(dispatch)
                Return True
            Catch
                _paletteShortcutPending = False
                Return False
            End Try
        End If

        dispatch()
        Return True
    End Function

    Public Function FocusWindowByKey(key As String) As Boolean
        Dim cleanKey = If(key, "").Trim()
        If cleanKey.Length = 0 Then Return False

        If String.Equals(cleanKey, PaletteIndexService.MainWindowId, StringComparison.OrdinalIgnoreCase) Then
            If _ownerForm Is Nothing OrElse _ownerForm.IsDisposed Then Return False
            FocusWindow(_ownerForm)
            Return True
        End If

        Dim rec As ManagedWindowRecord = Nothing
        If Not _windows.TryGetValue(cleanKey, rec) OrElse rec Is Nothing Then Return False
        If rec.Form Is Nothing OrElse rec.Form.IsDisposed Then
            RemoveTrackedWindow(cleanKey, rec, raiseEventFlag:=False)
            Return False
        End If
        FocusWindow(rec.Form)
        Return True
    End Function

    Public Sub RegisterFactory(windowKind As String, factory As Func(Of String, Form))
        Dim kind = If(windowKind, "").Trim()
        If kind.Length = 0 Then Throw New ArgumentException("Window kind must not be empty.", NameOf(windowKind))
        If factory Is Nothing Then Throw New ArgumentNullException(NameOf(factory))
        _factories(kind) = factory
    End Sub

    Public Function HasFactory(windowKind As String) As Boolean
        Dim kind = If(windowKind, "").Trim()
        If kind.Length = 0 Then Return False
        Return _factories.ContainsKey(kind)
    End Function

    Public Function GetWindow(windowKind As String, Optional instanceKey As String = "") As Form
        Dim key = BuildKey(windowKind, instanceKey)
        If key.Length = 0 Then Return Nothing

        Dim rec As ManagedWindowRecord = Nothing
        If Not _windows.TryGetValue(key, rec) OrElse rec Is Nothing Then Return Nothing
        If rec.Form Is Nothing OrElse rec.Form.IsDisposed Then
            RemoveTrackedWindow(key, rec, raiseEventFlag:=False)
            Return Nothing
        End If
        Return rec.Form
    End Function

    Public Function GetWindow(Of TForm As Form)(windowKind As String, Optional instanceKey As String = "") As TForm
        Return TryCast(GetWindow(windowKind, instanceKey), TForm)
    End Function

    Public Function TryHandleDictationHotkey(
        sourceForm As Form,
        e As KeyEventArgs,
        Optional windowKind As String = "",
        Optional instanceKey As String = "") As Boolean

        If e Is Nothing OrElse e.Handled OrElse DictationHotkeyHandler Is Nothing Then Return False
        If TypeOf sourceForm Is FormVoiceSettings Then Return False

        Dim rawSpec = If(DictationHotkeySpecProvider IsNot Nothing, DictationHotkeySpecProvider.Invoke(), VoiceHotkeyManager.DefaultHotkeySpec)
        Dim effectiveSpec = VoiceHotkeyManager.NormalizeHotkeySpec(rawSpec)
        If Not VoiceHotkeyManager.MatchesKeyDown(effectiveSpec, e) Then Return False

        e.Handled = True
        e.SuppressKeyPress = True
        DictationHotkeyHandler.Invoke(sourceForm, If(windowKind, "").Trim(), If(instanceKey, "").Trim())
        Return True
    End Function

    Public Function OpenOrFocus(
        windowKind As String,
        Optional instanceKey As String = "",
        Optional factory As Func(Of String, Form) = Nothing,
        Optional onCreated As Action(Of Form) = Nothing,
        Optional onFocused As Action(Of Form) = Nothing,
        Optional persistLayout As Boolean = True
    ) As Form
        Dim kind = If(windowKind, "").Trim()
        Dim inst = If(instanceKey, "").Trim()
        Dim key = BuildKey(kind, inst)
        If key.Length = 0 Then Throw New ArgumentException("Window kind must not be empty.", NameOf(windowKind))

        Dim existing = GetWindow(kind, inst)
        If existing IsNot Nothing Then
            FocusWindow(existing)
            If onFocused IsNot Nothing Then onFocused(existing)
            Return existing
        End If

        Dim creator = factory
        If creator Is Nothing Then
            If Not _factories.TryGetValue(kind, creator) OrElse creator Is Nothing Then
                Throw New InvalidOperationException($"No window factory registered for '{kind}'.")
            End If
        End If

        Dim form = creator(inst)
        If form Is Nothing Then
            Throw New InvalidOperationException($"Window factory for '{kind}' returned Nothing.")
        End If

        form.ShowInTaskbar = True
        If _ownerForm IsNot Nothing AndAlso Not _ownerForm.IsDisposed AndAlso _ownerForm.Icon IsNot Nothing AndAlso form.Icon Is Nothing Then
            form.Icon = _ownerForm.Icon
        End If

        If onCreated IsNot Nothing Then onCreated(form)

        Dim rec As New ManagedWindowRecord With {
            .Key = key,
            .WindowKind = kind,
            .InstanceKey = inst,
            .Form = form,
            .PersistLayout = persistLayout
        }

        rec.ClosingHandler = Sub(sender As Object, e As FormClosingEventArgs)
                                 If rec.PersistLayout AndAlso Not e.Cancel Then
                                     SaveWindowLayout(rec.Form, rec.WindowKind, rec.InstanceKey)
                                 End If
                             End Sub
        rec.ClosedHandler = Sub(sender As Object, e As FormClosedEventArgs)
                                RemoveTrackedWindow(rec.Key, rec, raiseEventFlag:=True)
                            End Sub
        rec.KeyDownHandler = Sub(sender As Object, e As KeyEventArgs)
                                 TryHandleDictationHotkey(rec.Form, e, rec.WindowKind, rec.InstanceKey)
                             End Sub

        form.KeyPreview = True
        AddHandler form.FormClosing, rec.ClosingHandler
        AddHandler form.FormClosed, rec.ClosedHandler
        AddHandler form.KeyDown, rec.KeyDownHandler
        _windows(key) = rec
        If TypeOf form Is ISelectionLinkParticipant Then
            _selectionBus.RegisterParticipant(DirectCast(form, ISelectionLinkParticipant))
        End If

        form.Show()
        FocusWindow(form)
        RaiseEvent WindowOpened(Me, New ManagedWindowInfo(rec.Key, rec.WindowKind, rec.InstanceKey, rec.Form))
        Return form
    End Function

    Public Function OpenOrFocus(Of TForm As Form)(
        windowKind As String,
        Optional instanceKey As String = "",
        Optional factory As Func(Of String, TForm) = Nothing,
        Optional onCreated As Action(Of TForm) = Nothing,
        Optional onFocused As Action(Of TForm) = Nothing,
        Optional persistLayout As Boolean = True
    ) As TForm
        Dim wrappedFactory As Func(Of String, Form) = Nothing
        If factory IsNot Nothing Then
            wrappedFactory = Function(inst As String) As Form
                                 Return factory(inst)
                             End Function
        End If

        Dim wrappedOnCreated As Action(Of Form) = Nothing
        If onCreated IsNot Nothing Then
            wrappedOnCreated = Sub(f As Form)
                                   Dim typed = TryCast(f, TForm)
                                   If typed IsNot Nothing Then onCreated(typed)
                               End Sub
        End If

        Dim wrappedOnFocused As Action(Of Form) = Nothing
        If onFocused IsNot Nothing Then
            wrappedOnFocused = Sub(f As Form)
                                   Dim typed = TryCast(f, TForm)
                                   If typed IsNot Nothing Then onFocused(typed)
                               End Sub
        End If

        Return TryCast(OpenOrFocus(windowKind, instanceKey, wrappedFactory, wrappedOnCreated, wrappedOnFocused, persistLayout), TForm)
    End Function

    Public Function GetOpenWindows() As IReadOnlyList(Of ManagedWindowInfo)
        PruneDisposed()
        Dim result As New List(Of ManagedWindowInfo)(_windows.Count)
        For Each rec In _windows.Values
            result.Add(New ManagedWindowInfo(rec.Key, rec.WindowKind, rec.InstanceKey, rec.Form))
        Next
        Return result
    End Function

    Public ReadOnly Property OpenCount As Integer
        Get
            PruneDisposed()
            Return _windows.Count
        End Get
    End Property

    Public Function CaptureOpenWindowEntries() As List(Of WorkspaceWindowEntry)
        PruneDisposed()
        Dim entries As New List(Of WorkspaceWindowEntry)(_windows.Count)
        For Each rec In _windows.Values
            If rec Is Nothing OrElse rec.Form Is Nothing OrElse rec.Form.IsDisposed Then Continue For
            Dim layout = CaptureWindowLayoutSnapshot(rec.Form, rec.WindowKind, rec.InstanceKey)
            Dim entry = WorkspaceWindowEntry.FromWindowLayoutData(layout)
            If entry IsNot Nothing Then entries.Add(entry)
        Next
        Return entries
    End Function

    Public Function CloseWindow(windowKind As String, Optional instanceKey As String = "") As Boolean
        Dim key = BuildKey(windowKind, instanceKey)
        If key.Length = 0 Then Return False

        Dim rec As ManagedWindowRecord = Nothing
        If Not _windows.TryGetValue(key, rec) OrElse rec Is Nothing Then Return False
        If rec.Form Is Nothing OrElse rec.Form.IsDisposed Then
            RemoveTrackedWindow(key, rec, raiseEventFlag:=False)
            Return False
        End If
        Try
            rec.Form.Close()
            Return True
        Catch
            Return False
        End Try
    End Function

    Public Function CloseWindowsExcept(keepKeys As IEnumerable(Of String)) As Integer
        PruneDisposed()
        Dim keep As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        If keepKeys IsNot Nothing Then
            For Each raw In keepKeys
                Dim trimmed = If(raw, "").Trim()
                If trimmed.Length > 0 Then keep.Add(trimmed)
            Next
        End If

        Dim closed As Integer = 0
        Dim snapshot As New List(Of ManagedWindowRecord)(_windows.Values)
        For Each rec In snapshot
            If rec Is Nothing Then Continue For
            If keep.Contains(rec.Key) Then Continue For
            If rec.Form Is Nothing OrElse rec.Form.IsDisposed Then
                RemoveTrackedWindow(rec.Key, rec, raiseEventFlag:=False)
                Continue For
            End If
            Try
                rec.Form.Close()
                closed += 1
            Catch
            End Try
        Next
        Return closed
    End Function

    Public Function RestoreWorkspacePreset(preset As WorkspacePreset, Optional onWindowReady As Action(Of ManagedWindowInfo) = Nothing) As WorkspaceRestoreResult
        Dim result As New WorkspaceRestoreResult()
        If preset Is Nothing Then
            result.Found = False
            Return result
        End If

        result.Found = True
        result.PresetName = If(preset.Name, "").Trim()

        Dim desiredKeys As New List(Of String)()
        If preset.Windows IsNot Nothing Then
            For Each entry In preset.Windows
                If entry Is Nothing Then Continue For
                Dim kind = If(entry.WindowKind, "").Trim()
                If kind.Length = 0 Then Continue For
                Dim key = BuildKey(kind, entry.InstanceKey)
                If key.Length > 0 Then desiredKeys.Add(key)
            Next
        End If

        result.ClosedCount = CloseWindowsExcept(desiredKeys)

        If preset.Windows IsNot Nothing Then
            For Each entry In preset.Windows
                If entry Is Nothing Then Continue For
                Dim kind = If(entry.WindowKind, "").Trim()
                If kind.Length = 0 Then Continue For
                Dim inst = If(entry.InstanceKey, "").Trim()
                Dim key = BuildKey(kind, inst)

                If Not HasFactory(kind) Then
                    result.SkippedWindows.Add(key)
                    Continue For
                End If

                Dim wasOpen = (GetWindow(kind, inst) IsNot Nothing)
                Try
                    Dim form = OpenOrFocus(kind, inst)
                    If entry.LayoutSnapshot IsNot Nothing Then
                        ApplyWindowLayout(form, entry.ToWindowLayoutData())
                    Else
                        Dim hasExplicitBounds = entry.X.HasValue AndAlso entry.Y.HasValue AndAlso
                            entry.Width.HasValue AndAlso entry.Height.HasValue AndAlso
                            entry.Width.Value > 0 AndAlso entry.Height.Value > 0
                        If hasExplicitBounds Then
                            If form.WindowState <> FormWindowState.Normal Then
                                form.WindowState = FormWindowState.Normal
                            End If
                            UiState.ApplyWindowBoundsSafely(form, entry.X, entry.Y, entry.Width, entry.Height, entry.Maximized, entry.MonitorDeviceName)
                        End If
                        If TypeOf form Is ISelectionLinkParticipant Then
                            DirectCast(form, ISelectionLinkParticipant).IsLinked = entry.IsLinked
                        End If
                    End If

                    FocusWindow(form)
                    If onWindowReady IsNot Nothing Then
                        onWindowReady(New ManagedWindowInfo(key, kind, inst, form))
                    End If

                    If wasOpen Then
                        result.FocusedCount += 1
                    Else
                        result.OpenedCount += 1
                    End If
                Catch ex As Exception
                    result.FailedWindows.Add($"{key}: {ex.Message}")
                End Try
            Next
        End If

        Return result
    End Function

    Public Sub CloseAll()
        If _isClosingAll Then Return
        _isClosingAll = True
        Try
            Dim snapshot As New List(Of ManagedWindowRecord)(_windows.Values)
            For Each rec In snapshot
                If rec Is Nothing Then Continue For
                If rec.Form Is Nothing OrElse rec.Form.IsDisposed Then
                    RemoveTrackedWindow(rec.Key, rec, raiseEventFlag:=False)
                    Continue For
                End If
                Try
                    rec.Form.Close()
                Catch
                End Try
            Next
        Finally
            _isClosingAll = False
        End Try
    End Sub

    Public Shared Sub FocusWindow(target As Form)
        If target Is Nothing OrElse target.IsDisposed Then Return
        If target.WindowState = FormWindowState.Minimized Then
            target.WindowState = FormWindowState.Normal
        End If
        If Not target.Visible Then
            target.Show()
        End If
        target.BringToFront()
        target.Activate()
    End Sub

    Public Shared Function ApplyWindowLayout(targetForm As Form, layout As WindowLayoutData) As Boolean
        If targetForm Is Nothing OrElse targetForm.IsDisposed OrElse layout Is Nothing Then Return False

        Dim hasValidBounds = layout.X.HasValue AndAlso layout.Y.HasValue AndAlso
            layout.Width.HasValue AndAlso layout.Height.HasValue AndAlso
            layout.Width.Value > 0 AndAlso layout.Height.Value > 0
        If hasValidBounds Then
            If targetForm.WindowState <> FormWindowState.Normal Then
                targetForm.WindowState = FormWindowState.Normal
            End If
            UiState.ApplyWindowBoundsSafely(targetForm, layout)
        End If

        If TypeOf targetForm Is IManagedWindowLayout Then
            DirectCast(targetForm, IManagedWindowLayout).ApplyWindowLayout(layout)
        ElseIf TypeOf targetForm Is ISelectionLinkParticipant Then
            DirectCast(targetForm, ISelectionLinkParticipant).IsLinked = layout.IsLinked
        End If
        Return True
    End Function

    Public Shared Function TryRestoreWindowLayout(targetForm As Form, windowKind As String, Optional instanceKey As String = "") As Boolean
        If targetForm Is Nothing OrElse targetForm.IsDisposed Then Return False
        Dim kind = If(windowKind, "").Trim()
        If kind.Length = 0 Then Return False
        Dim inst = If(instanceKey, "").Trim()

        Dim layout = WindowLayoutStore.LoadLayout(kind, inst)
        Dim usedFallback As Boolean = False
        If layout Is Nothing AndAlso inst.Length > 0 Then
            layout = WindowLayoutStore.LoadLayout(kind, "")
            usedFallback = (layout IsNot Nothing)
        End If
        If layout Is Nothing Then Return False
        If usedFallback Then layout.IsLinked = False

        Dim hasValidBounds = layout.X.HasValue AndAlso layout.Y.HasValue AndAlso
            layout.Width.HasValue AndAlso layout.Height.HasValue AndAlso
            layout.Width.Value > 0 AndAlso layout.Height.Value > 0
        If Not hasValidBounds Then Return False

        Return ApplyWindowLayout(targetForm, layout)
    End Function

    Public Shared Function CaptureWindowLayoutSnapshot(targetForm As Form, windowKind As String, Optional instanceKey As String = "", Optional existing As WindowLayoutData = Nothing) As WindowLayoutData
        If targetForm Is Nothing OrElse targetForm.IsDisposed Then Return Nothing
        Dim kind = If(windowKind, "").Trim()
        If kind.Length = 0 Then Return Nothing
        Dim inst = If(instanceKey, "").Trim()

        Dim captured = WindowLayoutStore.CaptureFromForm(targetForm, kind, inst, existing)
        If TypeOf targetForm Is ISelectionLinkParticipant Then
            captured.IsLinked = DirectCast(targetForm, ISelectionLinkParticipant).IsLinked
        End If
        If TypeOf targetForm Is IManagedWindowLayout Then
            DirectCast(targetForm, IManagedWindowLayout).CaptureWindowLayout(captured)
        End If
        Return captured
    End Function

    Public Shared Sub SaveWindowLayout(targetForm As Form, windowKind As String, Optional instanceKey As String = "")
        If targetForm Is Nothing OrElse targetForm.IsDisposed Then Return
        Dim kind = If(windowKind, "").Trim()
        If kind.Length = 0 Then Return
        Dim inst = If(instanceKey, "").Trim()

        Dim existing = WindowLayoutStore.LoadLayout(kind, inst)
        Dim captured = CaptureWindowLayoutSnapshot(targetForm, kind, inst, existing)
        If captured IsNot Nothing Then
            WindowLayoutStore.SaveLayout(kind, captured, inst)
        End If
    End Sub

    Public Shared Function GetWindowLinkState(target As Form) As Boolean
        If target Is Nothing OrElse target.IsDisposed Then Return False
        If TypeOf target Is ISelectionLinkParticipant Then
            Return DirectCast(target, ISelectionLinkParticipant).IsLinked
        End If
        Return False
    End Function

    Private Sub PruneDisposed()
        Dim stale As New List(Of ManagedWindowRecord)()
        For Each rec In _windows.Values
            If rec Is Nothing OrElse rec.Form Is Nothing OrElse rec.Form.IsDisposed Then
                stale.Add(rec)
            End If
        Next
        For Each rec In stale
            If rec IsNot Nothing Then RemoveTrackedWindow(rec.Key, rec, raiseEventFlag:=False)
        Next
    End Sub

    Private Sub RemoveTrackedWindow(key As String, rec As ManagedWindowRecord, raiseEventFlag As Boolean)
        If rec Is Nothing Then Return

        If rec.Form IsNot Nothing AndAlso TypeOf rec.Form Is ISelectionLinkParticipant Then
            _selectionBus.UnregisterParticipant(DirectCast(rec.Form, ISelectionLinkParticipant))
        End If

        If rec.Form IsNot Nothing AndAlso Not rec.Form.IsDisposed Then
            If rec.ClosingHandler IsNot Nothing Then RemoveHandler rec.Form.FormClosing, rec.ClosingHandler
            If rec.ClosedHandler IsNot Nothing Then RemoveHandler rec.Form.FormClosed, rec.ClosedHandler
            If rec.KeyDownHandler IsNot Nothing Then RemoveHandler rec.Form.KeyDown, rec.KeyDownHandler
        End If

        Dim current As ManagedWindowRecord = Nothing
        If _windows.TryGetValue(key, current) AndAlso Object.ReferenceEquals(current, rec) Then
            _windows.Remove(key)
        End If

        If raiseEventFlag Then
            RaiseEvent WindowClosed(Me, New ManagedWindowInfo(rec.Key, rec.WindowKind, rec.InstanceKey, rec.Form))
        End If
    End Sub
End Class
