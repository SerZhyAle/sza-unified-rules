Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Linq
Imports System.Text.RegularExpressions

''' <summary>
''' Extensibility hooks allowing sister features (CANONR-0930 selective sessions,
''' CANONR-0932 custom script presets, CANONR-0935 voice task dictation) to plug into
''' every FormProjectWorkspace window without dead placeholder buttons.
''' </summary>
Public NotInheritable Class ProjectWorkspaceHooks
    Public Shared Property SelectiveSessionHandler As Action(Of Form, RepoInfo, ProjectTicketRow) = Nothing
    Public Shared Property VoiceTaskHandler As Action(Of Form, RepoInfo, ProjectTicketRow) = Nothing
    Public Shared Property ProjectSessionsProvider As Func(Of String, IEnumerable(Of SessionRecord)) = Nothing
    Public Shared Property CustomScriptPresetsProvider As Func(Of String, String, IEnumerable(Of ProjectScriptEntry)) = Nothing
    Public Shared Event HooksChanged As EventHandler

    Private Sub New()
    End Sub

    Public Shared ReadOnly Property HasSelectiveSessionHandler As Boolean
        Get
            Return SelectiveSessionHandler IsNot Nothing
        End Get
    End Property

    Public Shared ReadOnly Property HasVoiceTaskHandler As Boolean
        Get
            Return VoiceTaskHandler IsNot Nothing
        End Get
    End Property

    Public Shared ReadOnly Property HasProjectSessionsProvider As Boolean
        Get
            Return ProjectSessionsProvider IsNot Nothing
        End Get
    End Property

    Public Shared ReadOnly Property HasCustomScriptPresetsProvider As Boolean
        Get
            Return CustomScriptPresetsProvider IsNot Nothing
        End Get
    End Property

    Public Shared Sub RegisterSelectiveSessionHandler(handler As Action(Of Form, RepoInfo, ProjectTicketRow))
        SelectiveSessionHandler = handler
        RaiseEvent HooksChanged(Nothing, EventArgs.Empty)
    End Sub

    Public Shared Sub RegisterVoiceTaskHandler(handler As Action(Of Form, RepoInfo, ProjectTicketRow))
        VoiceTaskHandler = handler
        RaiseEvent HooksChanged(Nothing, EventArgs.Empty)
    End Sub

    Public Shared Sub RegisterProjectSessionsProvider(provider As Func(Of String, IEnumerable(Of SessionRecord)))
        ProjectSessionsProvider = provider
        RaiseEvent HooksChanged(Nothing, EventArgs.Empty)
    End Sub

    Public Shared Sub RegisterCustomScriptPresetsProvider(provider As Func(Of String, String, IEnumerable(Of ProjectScriptEntry)))
        CustomScriptPresetsProvider = provider
        RaiseEvent HooksChanged(Nothing, EventArgs.Empty)
    End Sub
End Class

''' <summary>
''' Visual drag-and-drop queue reordering, Up/Down and Move to Package.. controls,
''' one-click ticket steering actions, extensible session/voice hooks, global view sync,
''' and inline WCAG AA rank-override notice for FormProjectWorkspace (CANONR-0976).
''' </summary>
Public Partial Class FormProjectWorkspace
    Private Shared ReadOnly ValidTargetPackagePattern As New Regex("^(?:\d+|--)$", RegexOptions.CultureInvariant)

    Private NotInheritable Class QueueDragPayload
        Public Property SourceTicket As ProjectTicketRow = Nothing
        Public Property SourcePackageKey As String = ""
        Public Property SourceRowIndex As Integer = -1
    End Class

    Private NotInheritable Class PackageChoiceItem
        Public Property PackageKey As String = ""
        Public Property DisplayText As String = ""

        Public Overrides Function ToString() As String
            Return DisplayText
        End Function
    End Class

    Private _isQueueMutationBusy As Boolean = False
    Private _isWorkspaceRunNowBusy As Boolean = False
    Private _queueContextMenu As ContextMenuStrip = Nothing
    Private _currentRankNoticeSignature As String = ""
    Private _dismissedRankNoticeSignature As String = ""

    Private _dragSourceRowIndex As Integer = -1
    Private _dragTargetRowIndex As Integer = -1
    Private _dragInsertAfter As Boolean = False
    Private _dragBoxFromMouseDown As Rectangle = Rectangle.Empty

    ' Steering toolbar controls.
    Protected pnlSteeringBar As FlowLayoutPanel
    Protected btnSteerUp As Button
    Protected btnSteerDown As Button
    Protected btnMovePackage As Button
    Protected btnSteerPin As Button
    Protected btnSteerHold As Button
    Protected btnSteerRelease As Button
    Protected btnSteerRunNow As Button
    Protected btnLaunchSession As Button
    Protected btnWorkspaceNewSpec As Button
    Protected btnDictateVoice As Button
    Protected lblSteeringBusy As Label

    ' Inline dismissible WCAG AA rank-override notice.
    Protected pnlRankNotice As TableLayoutPanel
    Protected lblRankNotice As Label
    Protected btnDismissRankNotice As Button

    ' ---- Pure testable helpers ----

    Public Shared Function BuildDeltaMoveArguments(ticketId As String, delta As Integer) As String()
        Dim cleanId = If(ticketId, "").Trim()
        If cleanId.Length = 0 OrElse delta = 0 Then Return Array.Empty(Of String)()
        Return {"-MoveTicket", cleanId, "-Delta", delta.ToString(CultureInfo.InvariantCulture)}
    End Function

    Public Shared Function BuildAnchorMoveArguments(ticketId As String, anchorTicketId As String, placeAfter As Boolean) As String()
        Dim cleanId = If(ticketId, "").Trim()
        Dim cleanAnchor = If(anchorTicketId, "").Trim()
        If cleanId.Length = 0 OrElse cleanAnchor.Length = 0 OrElse String.Equals(cleanId, cleanAnchor, StringComparison.OrdinalIgnoreCase) Then
            Return Array.Empty(Of String)()
        End If
        Return {"-MoveTicket", cleanId, If(placeAfter, "-AfterTicket", "-BeforeTicket"), cleanAnchor}
    End Function

    Public Shared Function BuildPackageMoveArguments(ticketId As String, targetPackageKey As String, Optional position As String = "Bottom") As String()
        Dim cleanId = If(ticketId, "").Trim()
        Dim cleanPkg = If(targetPackageKey, "").Trim()
        If cleanId.Length = 0 OrElse Not ValidTargetPackagePattern.IsMatch(cleanPkg) Then
            Return Array.Empty(Of String)()
        End If
        Dim normPos = If(String.Equals(If(position, "").Trim(), "Top", StringComparison.OrdinalIgnoreCase), "Top", "Bottom")
        Return {"-MoveTicket", cleanId, "-ToPackage", cleanPkg, "-Position", normPos}
    End Function

    Public Shared Function BuildAvailableTargetPackages(snap As ProjectWorkspaceSnapshot) As List(Of String)
        Dim seen As New HashSet(Of String)(StringComparer.Ordinal)
        Dim packages As New List(Of String)()
        If snap IsNot Nothing AndAlso snap.PackageGroups IsNot Nothing Then
            For Each grp In snap.PackageGroups
                If grp Is Nothing Then Continue For
                Dim key = If(grp.PackageKey, "").Trim()
                If key.Length = 0 OrElse String.Equals(key, "--", StringComparison.Ordinal) Then Continue For
                If ValidTargetPackagePattern.IsMatch(key) AndAlso seen.Add(key) Then
                    packages.Add(key)
                End If
            Next
        End If
        packages.Add("--")
        Return packages
    End Function

    Public Shared Function FormatPackageChoiceLabel(packageKey As String, currentRelease As String) As String
        Dim key = If(packageKey, "").Trim()
        Dim rel = If(currentRelease, "").Trim()
        If String.Equals(key, "--", StringComparison.Ordinal) Then
            Return "-- (Unscheduled)"
        End If
        If rel.Length > 0 AndAlso String.Equals(key, rel, StringComparison.Ordinal) Then
            Return $"Release {key} (current next release)"
        End If
        Return $"Release {key}"
    End Function

    Public Shared Function BuildSelectiveSessionFallbackPrompt(repoKey As String, ticket As ProjectTicketRow) As String
        If ticket Is Nothing OrElse String.IsNullOrWhiteSpace(ticket.Id) Then Return ""
        Dim cleanId = ticket.Id.Trim()
        If String.Equals(ticket.Status, "BlockQuestions", StringComparison.OrdinalIgnoreCase) OrElse ticket.HasPendingApproval Then
            Return $"/sza:spec-quiz {cleanId}"
        End If
        Return $"/sza:spec-to-audit {cleanId}"
    End Function

    Public Shared Function BuildWorkspacePinRankNotice(
        repoKey As String,
        pinnedTicketIds As IEnumerable(Of String),
        queueOrder As String,
        higherRankedProjects As IEnumerable(Of String)) As String

        If String.Equals(If(queueOrder, "").Trim(), "list", StringComparison.OrdinalIgnoreCase) Then Return ""
        Dim cleanRepo = If(repoKey, "").Trim()
        If cleanRepo.Length = 0 Then Return ""

        Dim ids = If(pinnedTicketIds, Array.Empty(Of String)()) _
            .Where(Function(id) Not String.IsNullOrWhiteSpace(id)) _
            .Select(Function(id) id.Trim()) _
            .Distinct(StringComparer.OrdinalIgnoreCase) _
            .ToList()
        If ids.Count = 0 Then Return ""

        Dim higher = If(higherRankedProjects, Array.Empty(Of String)()) _
            .Where(Function(k) Not String.IsNullOrWhiteSpace(k)) _
            .Select(Function(k) k.Trim()) _
            .ToList()
        If higher.Count = 0 Then Return ""

        If ids.Count = 1 Then
            Return MainForm.BuildPinRankNotice($"{cleanRepo}:{ids(0)}", queueOrder, higher)
        End If

        Dim extra = ids.Count - 1
        Return $"Pinned {cleanRepo}:{ids(0)} (+{extra.ToString(CultureInfo.InvariantCulture)} more) at the top of '{cleanRepo}'. Because the portfolio runs in project-rank order, higher-ranked project(s) ({String.Join(", ", higher)}) still run first. Use Run Now for an immediate pass, raise '{cleanRepo}' project rank, or switch to list order ('pq order list')."
    End Function

    ' ---- UI construction & lifecycle ----

    Private Sub InitializeSteeringUi()
        pnlSteeringBar = New FlowLayoutPanel With {
            .Name = "pnlSteeringBar",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .WrapContents = True,
            .Margin = New Padding(0),
            .Padding = New Padding(8, 3, 8, 3)
        }

        btnSteerUp = CreateSteeringButton("btnSteerUp", "▲ &Up", "Move selected ticket up one line inside its package (Alt+Up)")
        AddHandler btnSteerUp.Click, Sub() MoveSelectedTicketByDeltaAsync(-1)

        btnSteerDown = CreateSteeringButton("btnSteerDown", "▼ &Down", "Move selected ticket down one line inside its package (Alt+Down)")
        AddHandler btnSteerDown.Click, Sub() MoveSelectedTicketByDeltaAsync(1)

        btnMovePackage = CreateSteeringButton("btnMovePackage", "⇄ &Move to Package..", "Move selected ticket into an existing release package or -- unscheduled")
        AddHandler btnMovePackage.Click, Sub() MoveSelectedTicketToPackageAsync()

        btnSteerPin = CreateSteeringButton("btnSteerPin", "📌 &Pin", "Pin selected ticket to the top of this project's queue ('pq pin <repo>:<id>')")
        AddHandler btnSteerPin.Click, Sub() RunWorkspaceTicketSteerAsync("pin", "Pin")

        btnSteerHold = CreateSteeringButton("btnSteerHold", "⏸ &Hold", "Hold selected ticket so workers skip it ('pq hold <repo>:<id>')")
        AddHandler btnSteerHold.Click, Sub() RunWorkspaceTicketSteerAsync("hold", "Hold")

        btnSteerRelease = CreateSteeringButton("btnSteerRelease", "▶ Re&lease", "Release hold on selected ticket ('pq release <repo>:<id>')")
        AddHandler btnSteerRelease.Click, Sub() RunWorkspaceTicketSteerAsync("release", "Release")

        btnSteerRunNow = CreateSteeringButton("btnSteerRunNow", "⚡ Run &Now", "Run one immediate pass on the selected ticket ('pq start -Ticket <repo>:<id>')")
        AddHandler btnSteerRunNow.Click, Sub() RunWorkspaceTicketNowAsync()

        btnLaunchSession = CreateSteeringButton("btnLaunchSession", "💬 Launch &Session", "Launch a selective session scoped to this project or selected ticket")
        AddHandler btnLaunchSession.Click, Sub() LaunchSelectiveSessionAction()

        btnWorkspaceNewSpec = CreateSteeringButton("btnWorkspaceNewSpec", "📝 &New Spec..", "Draft a new specification pre-targeted to this project")
        AddHandler btnWorkspaceNewSpec.Click, Sub() OpenWorkspaceNewSpecAction()

        btnDictateVoice = CreateSteeringButton("btnDictateVoice", "🎤 &Dictate Voice Task", "Dictate a new task by voice for this project")
        btnDictateVoice.Visible = ProjectWorkspaceHooks.HasVoiceTaskHandler
        AddHandler btnDictateVoice.Click, Sub() TriggerVoiceTaskAction()

        lblSteeringBusy = New Label With {
            .Name = "lblSteeringBusy",
            .Text = "",
            .AutoSize = True,
            .UseMnemonic = False,
            .Visible = False,
            .Margin = New Padding(8, 6, 4, 2),
            .AccessibleName = "Queue steering status"
        }

        pnlSteeringBar.Controls.AddRange({
            btnSteerUp,
            btnSteerDown,
            btnMovePackage,
            btnSteerPin,
            btnSteerHold,
            btnSteerRelease,
            btnSteerRunNow,
            btnLaunchSession,
            btnWorkspaceNewSpec,
            btnDictateVoice,
            lblSteeringBusy
        })

        pnlRankNotice = New TableLayoutPanel With {
            .Name = "pnlRankNotice",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .ColumnCount = 2,
            .RowCount = 1,
            .Visible = False,
            .Margin = New Padding(0),
            .Padding = New Padding(10, 5, 10, 5)
        }
        pnlRankNotice.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlRankNotice.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        pnlRankNotice.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        lblRankNotice = New Label With {
            .Name = "lblRankNotice",
            .AutoSize = True,
            .UseMnemonic = False,
            .Dock = DockStyle.Fill,
            .Margin = New Padding(0, 3, 10, 3),
            .AccessibleName = "Global rank override notice"
        }

        btnDismissRankNotice = New Button With {
            .Name = "btnDismissRankNotice",
            .Text = "Dismiss",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(72, 24),
            .Padding = New Padding(6, 0, 6, 0),
            .Margin = New Padding(0, 1, 0, 1),
            .AccessibleName = "Dismiss rank override notice",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnDismissRankNotice.Click, AddressOf OnDismissRankNoticeClick

        pnlRankNotice.Controls.Add(lblRankNotice, 0, 0)
        pnlRankNotice.Controls.Add(btnDismissRankNotice, 1, 0)

        dgvQueue.AllowDrop = True
        AddHandler dgvQueue.SelectionChanged, AddressOf OnQueueSelectionChangedForSteering
        AddHandler dgvQueue.CellMouseUp, AddressOf OnQueueCellMouseUpForSteering
        AddHandler dgvQueue.MouseDown, AddressOf OnQueueDragMouseDown
        AddHandler dgvQueue.MouseMove, AddressOf OnQueueDragMouseMove
        AddHandler dgvQueue.MouseUp, AddressOf OnQueueDragMouseUp
        AddHandler dgvQueue.DragOver, AddressOf OnQueueDragOver
        AddHandler dgvQueue.DragLeave, AddressOf OnQueueDragLeave
        AddHandler dgvQueue.DragDrop, AddressOf OnQueueDragDrop
        AddHandler dgvQueue.Paint, AddressOf OnQueueDragPaint
    End Sub

    Private Function CreateSteeringButton(name As String, text As String, tipText As String) As Button
        Dim btn As New Button With {
            .Name = name,
            .Text = text,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(56, 26),
            .Padding = New Padding(6, 0, 6, 0),
            .Margin = New Padding(0, 1, 4, 1),
            .AccessibleName = text.Replace("&", "").Trim(),
            .AccessibleRole = AccessibleRole.PushButton
        }
        _tip.SetToolTip(btn, tipText)
        Return btn
    End Function

    Private Sub InitializeSteeringLifecycle()
        AddHandler ProjectWorkspaceHooks.HooksChanged, AddressOf OnWorkspaceHooksChanged
        UpdateHookControlVisibility()
        UpdateSteeringToolbarState()
    End Sub

    Private Sub DisposeSteeringResources()
        RemoveHandler ProjectWorkspaceHooks.HooksChanged, AddressOf OnWorkspaceHooksChanged
        _queueContextMenu?.Dispose()
        _queueContextMenu = Nothing
    End Sub

    Private Sub OnWorkspaceHooksChanged(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        If InvokeRequired Then
            Try
                BeginInvoke(New Action(Sub()
                                           If Not IsDisposed Then
                                               UpdateHookControlVisibility()
                                               OnDrawerHooksChanged()
                                           End If
                                       End Sub))
            Catch
            End Try
            Return
        End If
        UpdateHookControlVisibility()
        OnDrawerHooksChanged()
    End Sub

    Private Sub UpdateHookControlVisibility()
        If btnDictateVoice IsNot Nothing Then
            btnDictateVoice.Visible = ProjectWorkspaceHooks.HasVoiceTaskHandler
        End If
    End Sub

    Private Sub OnQueueSelectionChangedForSteering(sender As Object, e As EventArgs)
        If _isRenderingGrid OrElse IsDisposed Then Return
        UpdateSteeringToolbarState()
    End Sub

    Private Function GetSelectedQueueEntry() As QueueGridRowEntry
        If dgvQueue Is Nothing OrElse dgvQueue.SelectedRows.Count = 0 Then Return Nothing
        Return TryCast(dgvQueue.SelectedRows(0).Tag, QueueGridRowEntry)
    End Function

    Private Function GetSelectedTicketRow() As ProjectTicketRow
        Dim entry = GetSelectedQueueEntry()
        If entry Is Nothing OrElse entry.Kind <> QueueGridRowKind.TicketRow Then Return Nothing
        Return entry.Ticket
    End Function

    Private Sub UpdateSteeringToolbarState()
        If pnlSteeringBar Is Nothing OrElse IsDisposed Then Return
        Dim ticket = GetSelectedTicketRow()
        Dim hasTicket = (ticket IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(ticket.Id))
        Dim inQueueFile = (hasTicket AndAlso ticket.InQueueFile)
        Dim canMutateQueue = Not _isQueueMutationBusy

        If btnSteerUp IsNot Nothing Then btnSteerUp.Enabled = canMutateQueue AndAlso inQueueFile
        If btnSteerDown IsNot Nothing Then btnSteerDown.Enabled = canMutateQueue AndAlso inQueueFile
        If btnMovePackage IsNot Nothing Then btnMovePackage.Enabled = canMutateQueue AndAlso inQueueFile
        If btnSteerPin IsNot Nothing Then btnSteerPin.Enabled = canMutateQueue AndAlso hasTicket
        If btnSteerHold IsNot Nothing Then btnSteerHold.Enabled = canMutateQueue AndAlso hasTicket
        If btnSteerRelease IsNot Nothing Then btnSteerRelease.Enabled = canMutateQueue AndAlso hasTicket
        If btnSteerRunNow IsNot Nothing Then btnSteerRunNow.Enabled = (Not _isWorkspaceRunNowBusy) AndAlso hasTicket
        If btnLaunchSession IsNot Nothing Then btnLaunchSession.Enabled = True
        If btnWorkspaceNewSpec IsNot Nothing Then btnWorkspaceNewSpec.Enabled = True
        If btnDictateVoice IsNot Nothing Then
            btnDictateVoice.Visible = ProjectWorkspaceHooks.HasVoiceTaskHandler
            btnDictateVoice.Enabled = ProjectWorkspaceHooks.HasVoiceTaskHandler
        End If
    End Sub

    Private Sub SetQueueMutationBusy(busy As Boolean, Optional statusText As String = "")
        _isQueueMutationBusy = busy
        If lblSteeringBusy IsNot Nothing Then
            lblSteeringBusy.Text = If(busy, statusText, "")
            lblSteeringBusy.Visible = busy AndAlso Not String.IsNullOrWhiteSpace(statusText)
        End If
        UpdateSteeringToolbarState()
    End Sub

    Private Sub SetRunNowBusy(busy As Boolean, Optional statusText As String = "")
        _isWorkspaceRunNowBusy = busy
        If lblSteeringBusy IsNot Nothing Then
            If busy AndAlso Not String.IsNullOrWhiteSpace(statusText) Then
                lblSteeringBusy.Text = statusText
                lblSteeringBusy.Visible = True
            ElseIf Not _isQueueMutationBusy Then
                lblSteeringBusy.Text = ""
                lblSteeringBusy.Visible = False
            End If
        End If
        UpdateSteeringToolbarState()
    End Sub

    ' ---- Context menu ----

    Private Sub OnQueueCellMouseUpForSteering(sender As Object, e As DataGridViewCellMouseEventArgs)
        If e.Button <> MouseButtons.Right OrElse e.RowIndex < 0 OrElse e.RowIndex >= dgvQueue.Rows.Count Then Return
        dgvQueue.ClearSelection()
        dgvQueue.Rows(e.RowIndex).Selected = True
        Try
            dgvQueue.CurrentCell = dgvQueue.Rows(e.RowIndex).Cells(Math.Max(0, e.ColumnIndex))
        Catch
        End Try
        Dim entry = TryCast(dgvQueue.Rows(e.RowIndex).Tag, QueueGridRowEntry)
        If entry Is Nothing OrElse entry.Kind <> QueueGridRowKind.TicketRow OrElse entry.Ticket Is Nothing Then Return
        ShowQueueRowContextMenu(entry.Ticket, Cursor.Position)
    End Sub

    Private Sub ShowQueueRowContextMenu(ticket As ProjectTicketRow, screenPoint As Point)
        If ticket Is Nothing Then Return
        _queueContextMenu?.Dispose()
        Dim menu As New ContextMenuStrip() With {.ShowImageMargin = False}

        Dim canMutateQueue = Not _isQueueMutationBusy
        Dim inQueue = ticket.InQueueFile

        Dim mOpenSpec As New ToolStripMenuItem("Open Spec") With {
            .ToolTipText = $"Open the specification for {_repoKey}:{ticket.Id}"
        }
        AddHandler mOpenSpec.Click, Sub() OpenTicketSpec(ticket)

        Dim mUp As New ToolStripMenuItem("Move Up") With {
            .Enabled = canMutateQueue AndAlso inQueue,
            .ShortcutKeyDisplayString = "Alt+Up"
        }
        AddHandler mUp.Click, Sub() MoveSelectedTicketByDeltaAsync(-1)

        Dim mDown As New ToolStripMenuItem("Move Down") With {
            .Enabled = canMutateQueue AndAlso inQueue,
            .ShortcutKeyDisplayString = "Alt+Down"
        }
        AddHandler mDown.Click, Sub() MoveSelectedTicketByDeltaAsync(1)

        Dim mMovePkg As New ToolStripMenuItem("Move to Package..") With {
            .Enabled = canMutateQueue AndAlso inQueue
        }
        AddHandler mMovePkg.Click, Sub() MoveSelectedTicketToPackageAsync()

        Dim mPin As New ToolStripMenuItem("Pin") With {
            .Enabled = canMutateQueue,
            .ToolTipText = $"Pin {_repoKey}:{ticket.Id} at the top of this project's queue"
        }
        AddHandler mPin.Click, Sub() RunWorkspaceTicketSteerAsync("pin", "Pin")

        Dim mHold As New ToolStripMenuItem("Hold") With {
            .Enabled = canMutateQueue,
            .ToolTipText = $"Hold {_repoKey}:{ticket.Id} in the portfolio queue"
        }
        AddHandler mHold.Click, Sub() RunWorkspaceTicketSteerAsync("hold", "Hold")

        Dim mRelease As New ToolStripMenuItem("Release") With {
            .Enabled = canMutateQueue,
            .ToolTipText = $"Release hold on {_repoKey}:{ticket.Id}"
        }
        AddHandler mRelease.Click, Sub() RunWorkspaceTicketSteerAsync("release", "Release")

        Dim mRunNow As New ToolStripMenuItem("Run Now") With {
            .Enabled = Not _isWorkspaceRunNowBusy,
            .ToolTipText = $"Run one immediate pass on {_repoKey}:{ticket.Id}"
        }
        AddHandler mRunNow.Click, Sub() RunWorkspaceTicketNowAsync()

        Dim mSession As New ToolStripMenuItem("Launch Selective Session") With {
            .ToolTipText = $"Open an interactive session focused on {_repoKey}:{ticket.Id}"
        }
        AddHandler mSession.Click, Sub() LaunchSelectiveSessionAction()

        Dim mNewSpec As New ToolStripMenuItem("New Spec..") With {
            .ToolTipText = $"Draft a new specification for '{_repoKey}'"
        }
        AddHandler mNewSpec.Click, Sub() OpenWorkspaceNewSpecAction()

        menu.Items.AddRange({
            mOpenSpec,
            New ToolStripSeparator(),
            mUp, mDown, mMovePkg,
            New ToolStripSeparator(),
            mPin, mHold, mRelease, mRunNow,
            New ToolStripSeparator(),
            mSession, mNewSpec
        })

        If ProjectWorkspaceHooks.HasVoiceTaskHandler Then
            Dim mVoice As New ToolStripMenuItem("Dictate Voice Task") With {
                .ToolTipText = $"Dictate a new voice task for '{_repoKey}'"
            }
            AddHandler mVoice.Click, Sub() TriggerVoiceTaskAction()
            menu.Items.Add(mVoice)
        End If

        ThemeService.ApplyMenuTheme(menu, ThemeService.Palette)
        _queueContextMenu = menu
        menu.Show(screenPoint)
    End Sub

    ' ---- Drag-and-drop row reordering and cross-package moves ----

    Private Sub OnQueueDragMouseDown(sender As Object, e As MouseEventArgs)
        _dragSourceRowIndex = -1
        _dragBoxFromMouseDown = Rectangle.Empty
        If e.Button <> MouseButtons.Left OrElse _isQueueMutationBusy OrElse _isRenderingGrid Then Return

        Dim hit = dgvQueue.HitTest(e.X, e.Y)
        If hit.RowIndex < 0 OrElse hit.RowIndex >= dgvQueue.Rows.Count Then Return
        Dim entry = TryCast(dgvQueue.Rows(hit.RowIndex).Tag, QueueGridRowEntry)
        If entry Is Nothing OrElse entry.Kind <> QueueGridRowKind.TicketRow OrElse entry.Ticket Is Nothing OrElse Not entry.Ticket.InQueueFile Then Return

        _dragSourceRowIndex = hit.RowIndex
        Dim dragSize = SystemInformation.DragSize
        _dragBoxFromMouseDown = New Rectangle(e.X - dragSize.Width \ 2, e.Y - dragSize.Height \ 2, dragSize.Width, dragSize.Height)
    End Sub

    Private Sub OnQueueDragMouseMove(sender As Object, e As MouseEventArgs)
        If (e.Button And MouseButtons.Left) <> MouseButtons.Left Then Return
        If _dragSourceRowIndex < 0 OrElse _dragBoxFromMouseDown = Rectangle.Empty Then Return
        If _dragBoxFromMouseDown.Contains(e.X, e.Y) Then Return
        If _isQueueMutationBusy OrElse _dragSourceRowIndex >= dgvQueue.Rows.Count Then
            ResetDragVisualState()
            Return
        End If

        Dim entry = TryCast(dgvQueue.Rows(_dragSourceRowIndex).Tag, QueueGridRowEntry)
        If entry Is Nothing OrElse entry.Kind <> QueueGridRowKind.TicketRow OrElse entry.Ticket Is Nothing OrElse Not entry.Ticket.InQueueFile Then
            ResetDragVisualState()
            Return
        End If

        Dim payload As New QueueDragPayload With {
            .SourceTicket = entry.Ticket,
            .SourcePackageKey = entry.PackageKey,
            .SourceRowIndex = _dragSourceRowIndex
        }
        _dragBoxFromMouseDown = Rectangle.Empty
        Try
            dgvQueue.DoDragDrop(payload, DragDropEffects.Move)
        Finally
            ResetDragVisualState()
        End Try
    End Sub

    Private Sub OnQueueDragMouseUp(sender As Object, e As MouseEventArgs)
        _dragBoxFromMouseDown = Rectangle.Empty
        _dragSourceRowIndex = -1
    End Sub

    Private Sub OnQueueDragOver(sender As Object, e As DragEventArgs)
        If _isQueueMutationBusy OrElse e.Data Is Nothing OrElse Not e.Data.GetDataPresent(GetType(QueueDragPayload)) Then
            e.Effect = DragDropEffects.None
            ClearDragIndicator()
            Return
        End If

        Dim payload = TryCast(e.Data.GetData(GetType(QueueDragPayload)), QueueDragPayload)
        If payload Is Nothing OrElse payload.SourceTicket Is Nothing Then
            e.Effect = DragDropEffects.None
            ClearDragIndicator()
            Return
        End If

        Dim pt = dgvQueue.PointToClient(New Point(e.X, e.Y))
        Dim hit = dgvQueue.HitTest(pt.X, pt.Y)
        If hit.RowIndex < 0 OrElse hit.RowIndex >= dgvQueue.Rows.Count Then
            e.Effect = DragDropEffects.None
            ClearDragIndicator()
            Return
        End If

        Dim targetEntry = TryCast(dgvQueue.Rows(hit.RowIndex).Tag, QueueGridRowEntry)
        If targetEntry Is Nothing Then
            e.Effect = DragDropEffects.None
            ClearDragIndicator()
            Return
        End If

        If targetEntry.Kind = QueueGridRowKind.PackageHeader Then
            e.Effect = DragDropEffects.Move
            SetDragIndicator(hit.RowIndex, insertAfter:=True)
        ElseIf targetEntry.Kind = QueueGridRowKind.TicketRow AndAlso targetEntry.Ticket IsNot Nothing AndAlso
               targetEntry.Ticket.InQueueFile AndAlso Not String.Equals(targetEntry.Ticket.Id, payload.SourceTicket.Id, StringComparison.OrdinalIgnoreCase) Then
            Dim rowRect = dgvQueue.GetRowDisplayRectangle(hit.RowIndex, cutOverflow:=False)
            Dim after = (pt.Y >= rowRect.Top + rowRect.Height \ 2)
            e.Effect = DragDropEffects.Move
            SetDragIndicator(hit.RowIndex, insertAfter:=after)
        Else
            e.Effect = DragDropEffects.None
            ClearDragIndicator()
        End If
    End Sub

    Private Sub OnQueueDragLeave(sender As Object, e As EventArgs)
        ClearDragIndicator()
    End Sub

    Private Sub OnQueueDragDrop(sender As Object, e As DragEventArgs)
        Dim prevTarget = _dragTargetRowIndex
        Dim prevAfter = _dragInsertAfter
        ClearDragIndicator()

        If _isQueueMutationBusy OrElse e.Data Is Nothing OrElse Not e.Data.GetDataPresent(GetType(QueueDragPayload)) Then Return
        Dim payload = TryCast(e.Data.GetData(GetType(QueueDragPayload)), QueueDragPayload)
        If payload Is Nothing OrElse payload.SourceTicket Is Nothing Then Return

        Dim pt = dgvQueue.PointToClient(New Point(e.X, e.Y))
        Dim hit = dgvQueue.HitTest(pt.X, pt.Y)
        Dim targetIdx = If(hit.RowIndex >= 0 AndAlso hit.RowIndex < dgvQueue.Rows.Count, hit.RowIndex, prevTarget)
        If targetIdx < 0 OrElse targetIdx >= dgvQueue.Rows.Count Then Return

        Dim targetEntry = TryCast(dgvQueue.Rows(targetIdx).Tag, QueueGridRowEntry)
        If targetEntry Is Nothing Then Return

        If targetEntry.Kind = QueueGridRowKind.PackageHeader Then
            Dim args = BuildPackageMoveArguments(payload.SourceTicket.Id, targetEntry.PackageKey, "Top")
            If args.Length > 0 Then
                ExecuteQueueMoveAsync(args, $"Moved {payload.SourceTicket.Id} to {FormatPackageChoiceLabel(targetEntry.PackageKey, If(_lastSnapshot?.CurrentRelease, ""))}")
            End If
        ElseIf targetEntry.Kind = QueueGridRowKind.TicketRow AndAlso targetEntry.Ticket IsNot Nothing AndAlso
               targetEntry.Ticket.InQueueFile AndAlso Not String.Equals(targetEntry.Ticket.Id, payload.SourceTicket.Id, StringComparison.OrdinalIgnoreCase) Then
            Dim insertAfter = prevAfter
            If hit.RowIndex >= 0 Then
                Dim rowRect = dgvQueue.GetRowDisplayRectangle(targetIdx, cutOverflow:=False)
                insertAfter = (pt.Y >= rowRect.Top + rowRect.Height \ 2)
            End If
            Dim args = BuildAnchorMoveArguments(payload.SourceTicket.Id, targetEntry.Ticket.Id, insertAfter)
            If args.Length > 0 Then
                Dim relWord = If(insertAfter, "after", "before")
                ExecuteQueueMoveAsync(args, $"Moved {payload.SourceTicket.Id} {relWord} {targetEntry.Ticket.Id}")
            End If
        End If
    End Sub

    Private Sub OnQueueDragPaint(sender As Object, e As PaintEventArgs)
        If _dragTargetRowIndex < 0 OrElse _dragTargetRowIndex >= dgvQueue.Rows.Count Then Return
        Dim rect = dgvQueue.GetRowDisplayRectangle(_dragTargetRowIndex, cutOverflow:=False)
        If rect.Height <= 0 OrElse rect.Width <= 0 Then Return
        Dim lineY = If(_dragInsertAfter, rect.Bottom - 2, rect.Top)
        Using pen As New Pen(ThemeService.Palette.Accent, 2.0F)
            e.Graphics.DrawLine(pen, rect.Left, lineY, rect.Right, lineY)
        End Using
    End Sub

    Private Sub SetDragIndicator(rowIndex As Integer, insertAfter As Boolean)
        If _dragTargetRowIndex = rowIndex AndAlso _dragInsertAfter = insertAfter Then Return
        _dragTargetRowIndex = rowIndex
        _dragInsertAfter = insertAfter
        dgvQueue.Invalidate()
    End Sub

    Private Sub ClearDragIndicator()
        If _dragTargetRowIndex < 0 Then Return
        _dragTargetRowIndex = -1
        _dragInsertAfter = False
        dgvQueue.Invalidate()
    End Sub

    Private Sub ResetDragVisualState()
        _dragSourceRowIndex = -1
        _dragBoxFromMouseDown = Rectangle.Empty
        ClearDragIndicator()
    End Sub

    ' ---- Queue moves & steering actions ----

    Private Sub MoveSelectedTicketByDeltaAsync(delta As Integer)
        Dim ticket = GetSelectedTicketRow()
        If ticket Is Nothing OrElse Not ticket.InQueueFile Then Return
        Dim args = BuildDeltaMoveArguments(ticket.Id, delta)
        If args.Length = 0 Then Return
        Dim dirWord = If(delta < 0, "up", "down")
        ExecuteQueueMoveAsync(args, $"Moved {ticket.Id} {dirWord}")
    End Sub

    Private Sub MoveSelectedTicketToPackageAsync()
        Dim ticket = GetSelectedTicketRow()
        If ticket Is Nothing OrElse Not ticket.InQueueFile Then Return
        If _isQueueMutationBusy Then
            ShowNoticeBanner("Another queue update is already running, please wait..", isWarning:=True)
            Return
        End If

        Dim packages = BuildAvailableTargetPackages(_lastSnapshot)
        Dim curRel = If(_lastSnapshot IsNot Nothing, _lastSnapshot.CurrentRelease, "")
        Dim choice = PromptMoveToPackage(ticket, packages, curRel)
        If Not choice.Accepted Then Return

        Dim args = BuildPackageMoveArguments(ticket.Id, choice.PackageKey, choice.Position)
        If args.Length = 0 Then Return
        ExecuteQueueMoveAsync(args, $"Moved {ticket.Id} to {FormatPackageChoiceLabel(choice.PackageKey, curRel)} ({choice.Position})")
    End Sub

    Private Async Sub ExecuteQueueMoveAsync(moveArgs As String(), actionLabel As String)
        If _isQueueMutationBusy Then
            ShowNoticeBanner("Another queue update is already running, please wait..", isWarning:=True)
            _callbacks.LogMessage?.Invoke($"[{_repoKey}] Ignored overlapping queue move: {actionLabel}")
            Return
        End If
        If _repo Is Nothing OrElse String.IsNullOrWhiteSpace(_repo.Path) Then
            ShowNoticeBanner($"Cannot update queue: repository path is missing for '{_repoKey}'.", isWarning:=True)
            Return
        End If

        SetQueueMutationBusy(True, "Updating queue..")
        Try
            Dim res = Await PqCli.RunReleaseQueueAsync(_repo.Path, moveArgs)
            If IsDisposed Then Return
            If res.Success Then
                Dim msg = If(String.IsNullOrWhiteSpace(res.Output), actionLabel, res.Output.Trim().Split({vbCrLf, vbLf}, StringSplitOptions.RemoveEmptyEntries).LastOrDefault())
                If String.IsNullOrWhiteSpace(msg) Then msg = actionLabel
                ShowNoticeBanner(msg, isWarning:=False)
                NotifyGlobalPortfolioSync($"[{_repoKey}] {msg}")
            Else
                Dim err = If(String.IsNullOrWhiteSpace(res.Message), $"Queue move refused (exit {res.ExitCode.ToString(CultureInfo.InvariantCulture)}).", res.Message)
                ShowNoticeBanner($"Could not move ticket: {err}", isWarning:=True)
                _callbacks.LogMessage?.Invoke($"[{_repoKey}] Queue move failed (exit {res.ExitCode.ToString(CultureInfo.InvariantCulture)}): {err}")
            End If
        Catch ex As Exception
            If IsDisposed Then Return
            ShowNoticeBanner($"Queue move failed: {ex.Message}", isWarning:=True)
            _callbacks.LogMessage?.Invoke($"[{_repoKey}] Queue move failed: {ex.Message}")
        Finally
            If Not IsDisposed Then SetQueueMutationBusy(False)
        End Try
    End Sub

    Private Async Sub RunWorkspaceTicketSteerAsync(verb As String, verbTitle As String)
        Dim ticket = GetSelectedTicketRow()
        If ticket Is Nothing OrElse String.IsNullOrWhiteSpace(ticket.Id) Then Return
        If _isQueueMutationBusy Then
            ShowNoticeBanner("Another queue update is already running, please wait..", isWarning:=True)
            _callbacks.LogMessage?.Invoke($"[{_repoKey}] Ignored overlapping '{verb}' on {ticket.Id}")
            Return
        End If

        Dim target = $"{_repoKey}:{ticket.Id}"
        SetQueueMutationBusy(True, $"{verbTitle} {ticket.Id}..")
        Try
            Dim res = Await PqCli.RunSilentAsync(verb, target)
            If IsDisposed Then Return
            If res.Success Then
                Dim msg = MainForm.FormatSteerConsoleOutput(verb, target, res.Output)
                ShowNoticeBanner(msg, isWarning:=False)
                If String.Equals(verb, "pin", StringComparison.OrdinalIgnoreCase) Then
                    _dismissedRankNoticeSignature = ""
                    Dim orderMode = If(_lastSnapshot IsNot Nothing AndAlso _lastSnapshot.QueueOrder <> "", _lastSnapshot.QueueOrder, PortfolioState.GetQueueOrder())
                    Dim higher = If(_lastSnapshot IsNot Nothing, _lastSnapshot.HigherRankedProjects, New List(Of String)())
                    Dim rankNotice = BuildWorkspacePinRankNotice(_repoKey, {ticket.Id}, orderMode, higher)
                    If rankNotice <> "" Then
                        ShowRankOverrideNotice(rankNotice, $"{_repoKey}|{orderMode}|{String.Join(",", higher)}|{ticket.Id}")
                        _callbacks.LogMessage?.Invoke($"[{_repoKey}] Note: {rankNotice}")
                    End If
                End If
                NotifyGlobalPortfolioSync($"[{_repoKey}] {msg}")
            Else
                Dim err = If(String.IsNullOrWhiteSpace(res.Message), $"pq {verb} {target} failed (exit {res.ExitCode.ToString(CultureInfo.InvariantCulture)}).", res.Message)
                ShowNoticeBanner($"{verbTitle} failed: {err}", isWarning:=True)
                _callbacks.LogMessage?.Invoke($"[{_repoKey}] pq {verb} {target} failed (exit {res.ExitCode.ToString(CultureInfo.InvariantCulture)}): {err}")
            End If
        Catch ex As Exception
            If IsDisposed Then Return
            ShowNoticeBanner($"{verbTitle} failed: {ex.Message}", isWarning:=True)
            _callbacks.LogMessage?.Invoke($"[{_repoKey}] pq {verb} {target} failed: {ex.Message}")
        Finally
            If Not IsDisposed Then SetQueueMutationBusy(False)
        End Try
    End Sub

    Private Async Sub RunWorkspaceTicketNowAsync()
        Dim ticket = GetSelectedTicketRow()
        If ticket Is Nothing OrElse String.IsNullOrWhiteSpace(ticket.Id) Then Return
        If _isWorkspaceRunNowBusy Then
            ShowNoticeBanner("A Run Now pass is already executing in this window, please wait..", isWarning:=True)
            Return
        End If

        Dim target = $"{_repoKey}:{ticket.Id}"
        SetRunNowBusy(True, $"Running {ticket.Id}..")
        _callbacks.LogMessage?.Invoke($"[{_repoKey}] Run Now: 'pq start -Ticket {target}' - one pass on this ticket..")
        Try
            Dim res = Await PqCli.RunSilentAsync("start", "-Ticket", target)
            If IsDisposed Then Return
            If res.Success Then
                ShowNoticeBanner($"Run Now finished for {target} (exit 0).", isWarning:=False)
                NotifyGlobalPortfolioSync($"[{_repoKey}] Run Now finished for {target} (exit 0).")
            ElseIf res.ExitCode = 3 Then
                Dim reason = ExtractNotRunReason(res)
                ShowNoticeBanner($"Run Now skipped {target}: {reason}", isWarning:=True)
                _callbacks.LogMessage?.Invoke($"[{_repoKey}] Run Now {target}: not run (exit 3) - {reason}")
                MessageBox.Show(Me, $"'{target}' was not run.{Environment.NewLine}{Environment.NewLine}{reason}", "Run Now", MessageBoxButtons.OK, MessageBoxIcon.Information)
            Else
                Dim err = If(String.IsNullOrWhiteSpace(res.Message), $"exit {res.ExitCode.ToString(CultureInfo.InvariantCulture)}", res.Message)
                ShowNoticeBanner($"Run Now failed for {target}: {err}", isWarning:=True)
                _callbacks.LogMessage?.Invoke($"[{_repoKey}] pq start -Ticket {target} failed (exit {res.ExitCode.ToString(CultureInfo.InvariantCulture)}): {err}")
                MessageBox.Show(Me, $"pq start -Ticket {target} failed (exit {res.ExitCode.ToString(CultureInfo.InvariantCulture)}).{Environment.NewLine}{Environment.NewLine}{err}", "Run Now", MessageBoxButtons.OK, MessageBoxIcon.Warning)
            End If
        Catch ex As Exception
            If IsDisposed Then Return
            ShowNoticeBanner($"Run Now failed: {ex.Message}", isWarning:=True)
            _callbacks.LogMessage?.Invoke($"[{_repoKey}] Run Now failed for {target}: {ex.Message}")
        Finally
            If Not IsDisposed Then
                SetRunNowBusy(False)
                NotifyGlobalPortfolioSync("")
            End If
        End Try
    End Sub

    Private Shared Function ExtractNotRunReason(res As CliResult) As String
        If res Is Nothing Then Return "pq returned no output."
        Dim combined = If(res.Output, "") & Environment.NewLine & If(res.ErrorOutput, "")
        Dim lines = combined.Split({ControlChars.Cr, ControlChars.Lf}, StringSplitOptions.RemoveEmptyEntries) _
            .Select(Function(l) l.Trim()) _
            .Where(Function(l) l.Length > 0) _
            .ToList()
        Dim hit = lines.LastOrDefault(Function(l) l.StartsWith("pq: ticket", StringComparison.Ordinal) AndAlso l.Contains(" not run"))
        If hit IsNot Nothing Then Return hit
        Return If(lines.Count > 0, lines(lines.Count - 1), "pq gave no reason line.")
    End Function

    Private Sub LaunchSelectiveSessionAction()
        Dim ticket = GetSelectedTicketRow()
        If ProjectWorkspaceHooks.SelectiveSessionHandler IsNot Nothing Then
            _expectingWorkspaceSessionLaunch = True
            Try
                ProjectWorkspaceHooks.SelectiveSessionHandler.Invoke(Me, _repo, ticket)
            Catch ex As Exception
                ShowNoticeBanner($"Could not launch selective session: {ex.Message}", isWarning:=True)
                _callbacks.LogMessage?.Invoke($"[{_repoKey}] Selective session handler failed: {ex.Message}")
            Finally
                _expectingWorkspaceSessionLaunch = False
            End Try
            Return
        End If

        If _repo Is Nothing OrElse String.IsNullOrWhiteSpace(_repo.Path) Then
            ShowNoticeBanner($"Cannot launch session: repository path is missing for '{_repoKey}'.", isWarning:=True)
            Return
        End If

        Dim prompt = BuildSelectiveSessionFallbackPrompt(_repoKey, ticket)
        Dim launchErr = PqCli.OpenClaudeSession(_repo.Path, If(prompt.Length > 0, prompt, Nothing))
        If launchErr IsNot Nothing Then
            ShowNoticeBanner($"Could not open Claude session: {launchErr}", isWarning:=True)
            _callbacks.LogMessage?.Invoke($"[{_repoKey}] Cannot open Claude session: {launchErr}")
            MessageBox.Show(Me, $"Cannot open Claude session for '{_repoKey}':{Environment.NewLine}{launchErr}", "Launch Selective Session", MessageBoxButtons.OK, MessageBoxIcon.Warning)
        Else
            Dim targetDesc = If(ticket IsNot Nothing, $"{_repoKey}:{ticket.Id}", _repoKey)
            _callbacks.LogMessage?.Invoke($"[{_repoKey}] Launched interactive Claude session for {targetDesc}.")
            OnFallbackSelectiveSessionLaunched(ticket, prompt)
        End If
    End Sub

    Private Sub OpenWorkspaceNewSpecAction()
        If _callbacks.OpenNewSpec IsNot Nothing Then
            _callbacks.OpenNewSpec.Invoke(_repoKey)
            Return
        End If

        Dim dlg As New FormNewSpec(_repoKey)
        AddHandler dlg.SpecDrafted, Sub(s As Object, resultText As String)
                                        If Not IsDisposed Then
                                            NotifyGlobalPortfolioSync(resultText)
                                        End If
                                    End Sub
        dlg.Show(Me)
    End Sub

    Private Sub TriggerVoiceTaskAction()
        If ProjectWorkspaceHooks.VoiceTaskHandler Is Nothing Then Return
        Try
            ProjectWorkspaceHooks.VoiceTaskHandler.Invoke(Me, _repo, GetSelectedTicketRow())
        Catch ex As Exception
            ShowNoticeBanner($"Could not start voice dictation: {ex.Message}", isWarning:=True)
            _callbacks.LogMessage?.Invoke($"[{_repoKey}] Voice task handler failed: {ex.Message}")
        End Try
    End Sub

    Private Sub NotifyGlobalPortfolioSync(summary As String)
        _lastLoadedContextStamp = ""
        RefreshWorkspaceAsync(force:=True)
        If _callbacks.NotifyPortfolioMutation IsNot Nothing Then
            _callbacks.NotifyPortfolioMutation.Invoke(summary)
        Else
            If Not String.IsNullOrWhiteSpace(summary) Then
                _callbacks.LogMessage?.Invoke(summary)
            End If
            _callbacks.RequestPortfolioRefresh?.Invoke()
        End If
    End Sub

    ' ---- Move to Package.. dialog ----

    Private Function PromptMoveToPackage(
        ticket As ProjectTicketRow,
        packages As IList(Of String),
        currentRelease As String) As (Accepted As Boolean, PackageKey As String, Position As String)

        If ticket Is Nothing OrElse packages Is Nothing OrElse packages.Count = 0 Then
            Return (False, "", "Bottom")
        End If

        Using dlg As New Form()
            dlg.SuspendLayout()
            dlg.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
            dlg.AutoScaleMode = AutoScaleMode.Font
            dlg.Text = $"Move {ticket.Id} to Package"
            dlg.ClientSize = New Size(430, 210)
            dlg.MinimumSize = New Size(380, 200)
            dlg.FormBorderStyle = FormBorderStyle.Sizable
            dlg.MaximizeBox = True
            dlg.MinimizeBox = True
            dlg.StartPosition = FormStartPosition.CenterParent
            dlg.Font = Me.Font

            Dim tbl As New TableLayoutPanel With {
                .Name = "tblMovePackage",
                .Dock = DockStyle.Fill,
                .ColumnCount = 2,
                .RowCount = 4,
                .Padding = New Padding(12)
            }
            tbl.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
            tbl.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))

            Dim lblIntro As New Label With {
                .Name = "lblMoveIntro",
                .Text = $"Choose an existing release package (or -- unscheduled) for {ticket.Id}. New release packages are never created automatically.",
                .AutoSize = True,
                .UseMnemonic = False,
                .Dock = DockStyle.Fill,
                .Margin = New Padding(0, 0, 0, 10)
            }

            Dim lblPkg As New Label With {
                .Name = "lblMoveTargetPackage",
                .Text = "&Package:",
                .AutoSize = True,
                .Margin = New Padding(0, 5, 8, 6)
            }

            Dim cmbPackage As New ComboBox With {
                .Name = "cmbMoveTargetPackage",
                .Dock = DockStyle.Top,
                .DropDownStyle = ComboBoxStyle.DropDownList,
                .Margin = New Padding(0, 2, 0, 6),
                .AccessibleName = "Target release package"
            }

            Dim initialIndex = 0
            For i = 0 To packages.Count - 1
                Dim key = packages(i)
                cmbPackage.Items.Add(New PackageChoiceItem With {
                    .PackageKey = key,
                    .DisplayText = FormatPackageChoiceLabel(key, currentRelease)
                })
                If String.Equals(key, ticket.PackageKey, StringComparison.Ordinal) Then
                    initialIndex = i
                End If
            Next
            cmbPackage.SelectedIndex = initialIndex

            Dim lblPos As New Label With {
                .Name = "lblMovePosition",
                .Text = "P&osition:",
                .AutoSize = True,
                .Margin = New Padding(0, 5, 8, 4)
            }

            Dim cmbPos As New ComboBox With {
                .Name = "cmbMovePosition",
                .Dock = DockStyle.Top,
                .DropDownStyle = ComboBoxStyle.DropDownList,
                .Margin = New Padding(0, 2, 0, 4),
                .AccessibleName = "Insertion position inside target package"
            }
            cmbPos.Items.Add("Top")
            cmbPos.Items.Add("Bottom")
            cmbPos.SelectedIndex = 1

            Dim pnlBtns As New FlowLayoutPanel With {
                .Name = "pnlMoveButtons",
                .Dock = DockStyle.Fill,
                .FlowDirection = FlowDirection.RightToLeft,
                .AutoSize = True,
                .AutoSizeMode = AutoSizeMode.GrowAndShrink,
                .WrapContents = False,
                .Margin = New Padding(0, 10, 0, 0)
            }

            Dim btnCancel As New Button With {
                .Name = "btnMoveCancel",
                .Text = "Cancel",
                .DialogResult = DialogResult.Cancel,
                .AutoSize = True,
                .AutoSizeMode = AutoSizeMode.GrowAndShrink,
                .MinimumSize = New Size(80, 28),
                .Padding = New Padding(8, 0, 8, 0)
            }

            Dim btnOk As New Button With {
                .Name = "btnMoveOk",
                .Text = "Move",
                .DialogResult = DialogResult.OK,
                .AutoSize = True,
                .AutoSizeMode = AutoSizeMode.GrowAndShrink,
                .MinimumSize = New Size(84, 28),
                .Padding = New Padding(10, 0, 10, 0),
                .Margin = New Padding(0, 0, 6, 0)
            }

            pnlBtns.Controls.Add(btnCancel)
            pnlBtns.Controls.Add(btnOk)

            tbl.Controls.Add(lblIntro, 0, 0)
            tbl.SetColumnSpan(lblIntro, 2)
            tbl.Controls.Add(lblPkg, 0, 1)
            tbl.Controls.Add(cmbPackage, 1, 1)
            tbl.Controls.Add(lblPos, 0, 2)
            tbl.Controls.Add(cmbPos, 1, 2)
            tbl.Controls.Add(pnlBtns, 0, 3)
            tbl.SetColumnSpan(pnlBtns, 2)

            dlg.Controls.Add(tbl)
            dlg.AcceptButton = btnOk
            dlg.CancelButton = btnCancel

            dlg.ResumeLayout(False)
            dlg.PerformLayout()
            UiState.ClampDialogToWorkingArea(dlg)
            ThemeService.ApplyTheme(dlg)

            If dlg.ShowDialog(Me) = DialogResult.OK Then
                Dim selected = TryCast(cmbPackage.SelectedItem, PackageChoiceItem)
                Dim pos = If(cmbPos.SelectedItem IsNot Nothing, CStr(cmbPos.SelectedItem), "Bottom")
                If selected IsNot Nothing Then
                    Return (True, selected.PackageKey, pos)
                End If
            End If
            Return (False, "", "Bottom")
        End Using
    End Function

    ' ---- Inline dismissible WCAG AA rank-override notice ----

    Private Sub RenderRankOverrideNotice(snap As ProjectWorkspaceSnapshot)
        If pnlRankNotice Is Nothing OrElse lblRankNotice Is Nothing Then Return
        If snap Is Nothing Then
            pnlRankNotice.Visible = False
            lblRankNotice.Text = ""
            _currentRankNoticeSignature = ""
            Return
        End If

        Dim pinnedIds = If(snap.AllTickets, New List(Of ProjectTicketRow)()) _
            .Where(Function(t) t IsNot Nothing AndAlso t.IsPinned) _
            .Select(Function(t) t.Id) _
            .ToList()
        Dim higher = If(snap.HigherRankedProjects, New List(Of String)())
        Dim notice = BuildWorkspacePinRankNotice(_repoKey, pinnedIds, snap.QueueOrder, higher)
        If notice.Length = 0 Then
            pnlRankNotice.Visible = False
            lblRankNotice.Text = ""
            _currentRankNoticeSignature = ""
            Return
        End If

        Dim sig = $"{_repoKey}|{snap.QueueOrder}|{String.Join(",", higher)}|{String.Join(",", pinnedIds.OrderBy(Function(s) s, StringComparer.OrdinalIgnoreCase))}"
        _currentRankNoticeSignature = sig
        If String.Equals(sig, _dismissedRankNoticeSignature, StringComparison.Ordinal) Then
            pnlRankNotice.Visible = False
            Return
        End If
        ShowRankOverrideNotice(notice, sig)
    End Sub

    Private Sub ShowRankOverrideNotice(message As String, signature As String)
        If pnlRankNotice Is Nothing OrElse lblRankNotice Is Nothing Then Return
        _currentRankNoticeSignature = signature
        lblRankNotice.Text = message
        ApplyRankNoticeTheme()
        pnlRankNotice.Visible = True
    End Sub

    Private Sub OnDismissRankNoticeClick(sender As Object, e As EventArgs)
        _dismissedRankNoticeSignature = _currentRankNoticeSignature
        pnlRankNotice.Visible = False
    End Sub

    Private Sub ApplySteeringTheme()
        Dim p = ThemeService.Palette
        If pnlSteeringBar IsNot Nothing Then pnlSteeringBar.BackColor = p.SurfaceSunken
        If lblSteeringBusy IsNot Nothing Then lblSteeringBusy.ForeColor = p.TextMuted
        ApplyRankNoticeTheme()
        If _lastSnapshot IsNot Nothing Then
            RenderRankOverrideNotice(_lastSnapshot)
        End If
    End Sub

    Private Sub ApplyRankNoticeTheme()
        If pnlRankNotice Is Nothing OrElse lblRankNotice Is Nothing Then Return
        Dim dark = ThemeService.IsDark
        Dim backColor = If(dark, MainForm.HeldDarkBack, MainForm.HeldLightBack)
        Dim foreColor = If(dark, MainForm.HeldDarkFore, MainForm.HeldLightFore)
        pnlRankNotice.BackColor = backColor
        lblRankNotice.ForeColor = foreColor
    End Sub
End Class
