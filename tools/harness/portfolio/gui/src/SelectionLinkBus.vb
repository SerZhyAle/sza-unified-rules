Option Explicit On
Option Strict On

''' <summary>
''' Selection broadcast payload carried across linked PQShell windows.
''' </summary>
Public NotInheritable Class SelectionLinkEventArgs
    Inherits EventArgs

    Public ReadOnly Property ProjectKey As String
    Public ReadOnly Property TicketId As String
    Public ReadOnly Property SourceWindowId As String
    Public ReadOnly Property OccurredAtUtc As DateTime

    Public Sub New(projectKey As String, ticketId As String, sourceWindowId As String)
        Me.ProjectKey = If(projectKey, "").Trim()
        Me.TicketId = If(ticketId, "").Trim()
        Me.SourceWindowId = If(sourceWindowId, "").Trim()
        Me.OccurredAtUtc = DateTime.UtcNow
    End Sub

    Public ReadOnly Property Target As String
        Get
            If ProjectKey.Length = 0 Then Return ""
            If TicketId.Length = 0 Then Return ProjectKey
            Return $"{ProjectKey}:{TicketId}"
        End Get
    End Property
End Class

''' <summary>
''' Implemented by secondary PQShell windows that participate in opt-in selection linking.
''' </summary>
Public Interface ISelectionLinkParticipant
    ReadOnly Property SelectionWindowId As String
    Property IsLinked As Boolean
    Sub ApplyLinkedSelection(selection As SelectionLinkEventArgs)
End Interface

''' <summary>
''' In-process selection broadcast bus with a re-entrancy guard.
''' Unlinked participants (IsLinked = False) ignore broadcasts and remain pinned.
''' </summary>
Public Class SelectionLinkBus
    Public Const MainWindowId As String = "main"

    Private _isBroadcasting As Boolean = False
    Private _lastSelection As SelectionLinkEventArgs = Nothing
    Private ReadOnly _participants As New List(Of ISelectionLinkParticipant)()

    Public Event SelectionChanged As EventHandler(Of SelectionLinkEventArgs)

    Public ReadOnly Property IsBroadcasting As Boolean
        Get
            Return _isBroadcasting
        End Get
    End Property

    Public ReadOnly Property LastSelection As SelectionLinkEventArgs
        Get
            Return _lastSelection
        End Get
    End Property

    Public ReadOnly Property ParticipantCount As Integer
        Get
            Return _participants.Count
        End Get
    End Property

    Public Sub RegisterParticipant(participant As ISelectionLinkParticipant)
        If participant Is Nothing Then Return
        For Each existing In _participants
            If Object.ReferenceEquals(existing, participant) Then Return
        Next
        _participants.Add(participant)
    End Sub

    Public Sub UnregisterParticipant(participant As ISelectionLinkParticipant)
        If participant Is Nothing Then Return
        For i = _participants.Count - 1 To 0 Step -1
            If Object.ReferenceEquals(_participants(i), participant) Then
                _participants.RemoveAt(i)
            End If
        Next
    End Sub

    Public Function Publish(projectKey As String, ticketId As String, sourceWindowId As String) As Boolean
        If _isBroadcasting Then Return False
        Dim proj = If(projectKey, "").Trim()
        Dim ticket = If(ticketId, "").Trim()
        Dim src = If(sourceWindowId, "").Trim()
        If proj.Length = 0 AndAlso ticket.Length = 0 Then Return False

        _isBroadcasting = True
        Try
            Dim args As New SelectionLinkEventArgs(proj, ticket, src)
            _lastSelection = args

            Dim snapshot = _participants.ToArray()
            For Each p In snapshot
                If p Is Nothing Then Continue For
                If TypeOf p Is Control AndAlso DirectCast(p, Control).IsDisposed Then Continue For
                If Not p.IsLinked Then Continue For
                If src.Length > 0 AndAlso String.Equals(p.SelectionWindowId, src, StringComparison.OrdinalIgnoreCase) Then Continue For
                DeliverToParticipant(p, args)
            Next

            Try
                RaiseEvent SelectionChanged(Me, args)
            Catch
            End Try
            Return True
        Finally
            _isBroadcasting = False
        End Try
    End Function

    Public Function SyncParticipant(participant As ISelectionLinkParticipant) As Boolean
        If participant Is Nothing OrElse Not participant.IsLinked OrElse _isBroadcasting OrElse _lastSelection Is Nothing Then Return False
        If TypeOf participant Is Control AndAlso DirectCast(participant, Control).IsDisposed Then Return False
        If _lastSelection.SourceWindowId.Length > 0 AndAlso
           String.Equals(participant.SelectionWindowId, _lastSelection.SourceWindowId, StringComparison.OrdinalIgnoreCase) Then
            Return False
        End If

        _isBroadcasting = True
        Try
            DeliverToParticipant(participant, _lastSelection)
            Return True
        Finally
            _isBroadcasting = False
        End Try
    End Function

    Private Shared Sub DeliverToParticipant(participant As ISelectionLinkParticipant, args As SelectionLinkEventArgs)
        Try
            Dim ctrl = TryCast(participant, Control)
            If ctrl IsNot Nothing AndAlso ctrl.IsHandleCreated AndAlso ctrl.InvokeRequired Then
                ctrl.BeginInvoke(New Action(Sub()
                                                If Not ctrl.IsDisposed AndAlso participant.IsLinked Then
                                                    Try
                                                        participant.ApplyLinkedSelection(args)
                                                    Catch
                                                    End Try
                                                End If
                                            End Sub))
            Else
                participant.ApplyLinkedSelection(args)
            End If
        Catch
        End Try
    End Sub
End Class

''' <summary>
''' Shared helper for the compact Link/Pin toggle button on secondary PQShell windows.
''' Defaults to unlinked (Pinned, False) per CANONR-0927 Section 7.
''' </summary>
Public NotInheritable Class SelectionLinkUi
    Public Const PinnedText As String = "📌 Pinned"
    Public Const LinkedText As String = "🔗 Linked"

    Private Sub New()
    End Sub

    Public Shared Function CreateToggleButton(Optional tip As ToolTip = Nothing) As Button
        Dim btn As New Button With {
            .Name = "btnLinkToggle",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(86, 28),
            .Padding = New Padding(6, 0, 6, 0),
            .Margin = New Padding(0, 2, 6, 2),
            .AccessibleRole = AccessibleRole.PushButton
        }
        ApplyToggleVisual(btn, isLinked:=False, tip:=tip)
        Return btn
    End Function

    Public Shared Sub ApplyToggleVisual(btn As Button, isLinked As Boolean, Optional tip As ToolTip = Nothing)
        If btn Is Nothing OrElse btn.IsDisposed Then Return
        btn.FlatStyle = FlatStyle.Flat
        btn.FlatAppearance.BorderSize = 1
        Dim p = ThemeService.Palette

        If isLinked Then
            btn.Text = LinkedText
            btn.AccessibleName = "Selection link: Linked (click to pin)"
            btn.BackColor = p.Accent
            btn.ForeColor = p.AccentText
            btn.FlatAppearance.BorderColor = p.Accent
            btn.FlatAppearance.MouseOverBackColor = p.AccentHover
            btn.FlatAppearance.MouseDownBackColor = p.Accent
            tip?.SetToolTip(btn, "Linked: follows project and ticket selection from other PQShell windows. Click to pin.")
        Else
            btn.Text = PinnedText
            btn.AccessibleName = "Selection link: Pinned (click to link)"
            btn.BackColor = p.ControlFace
            btn.ForeColor = p.TextPrimary
            btn.FlatAppearance.BorderColor = p.Border
            btn.FlatAppearance.MouseOverBackColor = p.ControlHover
            btn.FlatAppearance.MouseDownBackColor = p.ControlPressed
            tip?.SetToolTip(btn, "Pinned (unlinked): ignores selection changes from other windows. Click to follow selection.")
        End If
    End Sub
End Class
