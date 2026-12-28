Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Linq

''' <summary>
''' Dashboard surface types supported by FormDetachedPanel.
''' </summary>
Public Enum DetachedPanelSurface
    Projects = 0
    Queue = 1
    Releases = 2
    Workers = 3
    Passes = 4
End Enum

''' <summary>
''' Read-only live snapshot pushed from MainForm to open detached panels without spawning duplicate polls.
''' </summary>
Public Class DashboardLiveSnapshot
    Public Property Repos As IReadOnlyList(Of RepoInfo) = Array.Empty(Of RepoInfo)()
    Public Property Workers As IReadOnlyList(Of WorkerInfo) = Array.Empty(Of WorkerInfo)()
    Public Property Passes As IReadOnlyList(Of PassInfo) = Array.Empty(Of PassInfo)()
    Public Property Queue As QueueSnapshot = Nothing
    Public Property Walk As WalkSnapshot = Nothing
    Public Property Inbox As InboxSnapshot = Nothing
    Public Property Releases As ReleasesSnapshot = Nothing
    Public Property StopInfo As StopInfo = Nothing
    Public Property CapturedAt As DateTime = DateTime.Now
End Class

''' <summary>
''' Host callbacks allowing a detached panel to delegate refreshes, menus, and navigation to MainForm.
''' </summary>
Public Class DetachedPanelHostCallbacks
    Public Property RequestRefresh As Action = Nothing
    Public Property OpenTicketSpec As Action(Of String, String) = Nothing
    Public Property OpenReleaseNotes As Action(Of String) = Nothing
    Public Property ListRepoQueued As Action(Of RepoInfo) = Nothing
    Public Property ListInbox As Action(Of RepoInfo, String) = Nothing
    Public Property ShowRepoActionsMenu As Action(Of RepoInfo, Point) = Nothing
    Public Property ShowWorkerActionsMenu As Action(Of WorkerInfo, Point) = Nothing
    Public Property ToggleWorkerDrainStop As Func(Of WorkerInfo, Task) = Nothing
    Public Property NotifySelection As Action(Of String, String) = Nothing
    Public Property SelectionBus As SelectionLinkBus = Nothing
End Class

''' <summary>
''' Reusable modeless tear-off window hosting one live PQShell dashboard surface
''' (Projects, Queue, Releases, Active Workers, or Recent Passes) without duplicate CLI polls.
''' </summary>
Public Class FormDetachedPanel
    Inherits Form
    Implements IManagedWindowLayout, ISelectionLinkParticipant

    Private Structure GridViewState
        Public FirstRow As Integer
        Public HorizOffset As Integer
        Public SelectedKey As String
    End Structure

    Private NotInheritable Class DetachedRowEntry
        Public Property RowKey As String = ""
        Public Property SecondaryKey As String = ""
        Public Property RepoKey As String = ""
        Public Property TicketId As String = ""
        Public Property SearchText As String = ""
        Public Property Tag As Object = Nothing
        Public Property Cells As New Dictionary(Of String, Object)(StringComparer.Ordinal)
        Public Property SortValues As New Dictionary(Of String, Object)(StringComparer.Ordinal)
        Public Property CellTips As New Dictionary(Of String, String)(StringComparer.Ordinal)
        Public Property CellForeColors As New Dictionary(Of String, Color)(StringComparer.Ordinal)
        Public Property CellBackColors As New Dictionary(Of String, Color)(StringComparer.Ordinal)
        Public Property CellSelBackColors As New Dictionary(Of String, Color)(StringComparer.Ordinal)
        Public Property CellSelForeColors As New Dictionary(Of String, Color)(StringComparer.Ordinal)
        Public Property CellBoldColumns As New HashSet(Of String)(StringComparer.Ordinal)
        Public Property RowForeColor As Color? = Nothing
        Public Property RowBold As Boolean = False
    End Class

    Private Const AllProjectsLabel As String = "All projects"

    Private ReadOnly _surface As DetachedPanelSurface
    Private ReadOnly _windowKind As String
    Private ReadOnly _instanceKey As String
    Private ReadOnly _pinnedProjectKey As String
    Private ReadOnly _callbacks As DetachedPanelHostCallbacks

    Private pnlDetachedHeader As FlowLayoutPanel
    Private lblProjectFilter As Label
    Private cmbProjectFilter As ComboBox
    Private lblSearchFilter As Label
    Private txtSearchFilter As TextBox
    Private btnClearFilter As Button
    Private btnLinkToggle As Button
    Private btnRefresh As Button
    Private btnStopWorker As Button
    Private lblSubSummary As Label
    Private dgvPanel As DataGridView
    Private _tip As ToolTip
    Private _stopWorkerBusy As Boolean = False

    Private _boldFont As Font = Nothing
    Private _lastSnapshot As DashboardLiveSnapshot = Nothing
    Private _isLoaded As Boolean = False
    Private _isRendering As Boolean = False
    Private _suppressFilterEvents As Boolean = False
    Private _isLinked As Boolean = False
    Private _suppressLinkBroadcast As Boolean = False
    Private _projectFilter As String = ""
    Private _searchFilter As String = ""
    Private _sortColumn As String = ""
    Private _sortDirection As SortOrder = SortOrder.None
    Private _lastRenderSig As String = ""

    Public ReadOnly Property Surface As DetachedPanelSurface
        Get
            Return _surface
        End Get
    End Property

    Public ReadOnly Property WindowKind As String
        Get
            Return _windowKind
        End Get
    End Property

    Public ReadOnly Property InstanceKey As String
        Get
            Return _instanceKey
        End Get
    End Property

    Public ReadOnly Property ProjectFilter As String
        Get
            Return _projectFilter
        End Get
    End Property

    Public ReadOnly Property SearchFilter As String
        Get
            Return _searchFilter
        End Get
    End Property

    Public ReadOnly Property SortColumnName As String
        Get
            Return _sortColumn
        End Get
    End Property

    Public ReadOnly Property SortDirection As SortOrder
        Get
            Return _sortDirection
        End Get
    End Property

    Public ReadOnly Property SelectionWindowId As String Implements ISelectionLinkParticipant.SelectionWindowId
        Get
            Return WindowManager.BuildKey(_windowKind, _instanceKey)
        End Get
    End Property

    Public Property IsLinked As Boolean Implements ISelectionLinkParticipant.IsLinked
        Get
            Return _isLinked
        End Get
        Set(value As Boolean)
            SetLinkedState(value, syncFromBus:=False)
        End Set
    End Property

    Public Shared Function GetWindowKind(surface As DetachedPanelSurface) As String
        Select Case surface
            Case DetachedPanelSurface.Projects : Return WindowManager.KindPanelProjects
            Case DetachedPanelSurface.Queue : Return WindowManager.KindPanelQueue
            Case DetachedPanelSurface.Releases : Return WindowManager.KindPanelReleases
            Case DetachedPanelSurface.Workers : Return WindowManager.KindPanelWorkers
            Case DetachedPanelSurface.Passes : Return WindowManager.KindPanelPasses
            Case Else : Return WindowManager.KindPanelProjects
        End Select
    End Function

    Public Shared Function GetSurfaceTitle(surface As DetachedPanelSurface) As String
        Select Case surface
            Case DetachedPanelSurface.Projects : Return "Projects"
            Case DetachedPanelSurface.Queue : Return "Queue"
            Case DetachedPanelSurface.Releases : Return "Releases"
            Case DetachedPanelSurface.Workers : Return "Active Workers"
            Case DetachedPanelSurface.Passes : Return "Recent Passes"
            Case Else : Return "Dashboard Panel"
        End Select
    End Function

    Public Shared Function BuildInstanceKey(projectKey As String) As String
        Dim clean = If(projectKey, "").Trim()
        If clean.Length = 0 Then Return ""
        If clean.StartsWith("project:", StringComparison.OrdinalIgnoreCase) Then
            Dim raw = clean.Substring("project:".Length).Trim()
            Return If(raw.Length = 0, "", "project:" & raw)
        End If
        Return "project:" & clean
    End Function

    Public Shared Function ParseProjectFromInstanceKey(instanceKey As String) As String
        Dim clean = If(instanceKey, "").Trim()
        If clean.StartsWith("project:", StringComparison.OrdinalIgnoreCase) Then
            Return clean.Substring("project:".Length).Trim()
        End If
        Return ""
    End Function

    Public Sub New(surface As DetachedPanelSurface, Optional instanceKey As String = "", Optional callbacks As DetachedPanelHostCallbacks = Nothing)
        _surface = surface
        _windowKind = GetWindowKind(surface)
        _instanceKey = If(instanceKey, "").Trim()
        _pinnedProjectKey = ParseProjectFromInstanceKey(_instanceKey)
        _projectFilter = _pinnedProjectKey
        _callbacks = If(callbacks, New DetachedPanelHostCallbacks())

        InitializeComponent()
        ConfigureColumns()
        UpdateWindowTitle()
    End Sub

    Private Function GridLayoutKey() As String
        Return "dgv_" & _windowKind
    End Function

    Private Function DefaultClientSize() As Size
        Select Case _surface
            Case DetachedPanelSurface.Projects : Return New Size(1040, 560)
            Case DetachedPanelSurface.Queue : Return New Size(960, 560)
            Case DetachedPanelSurface.Releases : Return New Size(1040, 560)
            Case DetachedPanelSurface.Workers : Return New Size(860, 420)
            Case DetachedPanelSurface.Passes : Return New Size(1020, 520)
            Case Else : Return New Size(960, 520)
        End Select
    End Function

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = DefaultClientSize()
        Me.MinimumSize = New Size(520, 320)
        Me.FormBorderStyle = FormBorderStyle.Sizable
        Me.MaximizeBox = True
        Me.MinimizeBox = True
        Me.ShowInTaskbar = True
        Me.StartPosition = FormStartPosition.CenterScreen
        Me.KeyPreview = True
        Me.Font = New Font("Segoe UI", 9.0F)

        _tip = New ToolTip()

        pnlDetachedHeader = New FlowLayoutPanel With {
            .Name = "pnlDetachedHeader",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .WrapContents = True,
            .Padding = New Padding(8, 5, 8, 5)
        }

        lblProjectFilter = New Label With {
            .Name = "lblProjectFilter",
            .Text = "Project:",
            .AutoSize = True,
            .Margin = New Padding(0, 7, 4, 4)
        }

        cmbProjectFilter = New ComboBox With {
            .Name = "cmbProjectFilter",
            .DropDownStyle = ComboBoxStyle.DropDownList,
            .Width = 150,
            .Margin = New Padding(0, 3, 10, 3),
            .AccessibleName = "Filter by project"
        }
        cmbProjectFilter.Items.Add(AllProjectsLabel)
        cmbProjectFilter.SelectedIndex = 0
        _tip.SetToolTip(cmbProjectFilter, "Limits visible rows to one project")
        AddHandler cmbProjectFilter.SelectedIndexChanged, AddressOf OnProjectFilterChanged

        lblSearchFilter = New Label With {
            .Name = "lblSearchFilter",
            .Text = "Filter:",
            .AutoSize = True,
            .Margin = New Padding(0, 7, 4, 4)
        }

        txtSearchFilter = New TextBox With {
            .Name = "txtSearchFilter",
            .Width = 170,
            .PlaceholderText = "Search rows..",
            .Margin = New Padding(0, 3, 6, 3),
            .AccessibleName = "Filter visible rows"
        }
        _tip.SetToolTip(txtSearchFilter, "Shows only rows containing this text")
        AddHandler txtSearchFilter.TextChanged, AddressOf OnSearchFilterChanged

        btnClearFilter = New Button With {
            .Name = "btnClearFilter",
            .Text = "Clear",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(56, 28),
            .Padding = New Padding(6, 0, 6, 0),
            .Margin = New Padding(0, 2, 6, 2),
            .AccessibleName = "Clear active filters",
            .AccessibleRole = AccessibleRole.PushButton
        }
        _tip.SetToolTip(btnClearFilter, "Clears project and text filters")
        AddHandler btnClearFilter.Click, AddressOf OnClearFilterClick

        btnLinkToggle = SelectionLinkUi.CreateToggleButton(_tip)
        AddHandler btnLinkToggle.Click, AddressOf OnLinkToggleClick

        btnRefresh = New Button With {
            .Name = "btnRefresh",
            .Text = "↻ &Refresh",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(88, 28),
            .Padding = New Padding(6, 0, 6, 0),
            .Margin = New Padding(0, 2, 10, 2),
            .AccessibleName = "Refresh dashboard data",
            .AccessibleRole = AccessibleRole.PushButton
        }
        _tip.SetToolTip(btnRefresh, "Requests a fresh snapshot from the main window (F5)")
        AddHandler btnRefresh.Click, Sub() _callbacks.RequestRefresh?.Invoke()

        btnStopWorker = New Button With {
            .Name = "btnStopWorker",
            .Text = "⏹ Stop after ticket",
            .UseMnemonic = False,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(140, 28),
            .Padding = New Padding(6, 0, 6, 0),
            .Margin = New Padding(0, 2, 10, 2),
            .Enabled = False,
            .Visible = (_surface = DetachedPanelSurface.Workers),
            .AccessibleName = "Stop selected worker after current ticket",
            .AccessibleRole = AccessibleRole.PushButton
        }
        _tip.SetToolTip(btnStopWorker, "Select an active worker row to let it finish its current ticket and exit without taking another one ('pq stop -Worker <slot> -Level drain')")
        AddHandler btnStopWorker.Click, AddressOf OnStopWorkerClick

        lblSubSummary = New Label With {
            .Name = "lblSubSummary",
            .Text = "Waiting for live data..",
            .AutoSize = True,
            .UseMnemonic = False,
            .Margin = New Padding(2, 7, 4, 4),
            .AccessibleName = "Panel summary"
        }

        pnlDetachedHeader.Controls.AddRange({
            lblProjectFilter, cmbProjectFilter,
            lblSearchFilter, txtSearchFilter,
            btnClearFilter, btnLinkToggle, btnRefresh
        })
        If _surface = DetachedPanelSurface.Workers Then
            pnlDetachedHeader.Controls.Add(btnStopWorker)
        End If
        pnlDetachedHeader.Controls.Add(lblSubSummary)

        dgvPanel = New DataGridView With {
            .Name = "dgvPanel",
            .Dock = DockStyle.Fill,
            .ReadOnly = True,
            .AllowUserToAddRows = False,
            .AllowUserToDeleteRows = False,
            .AllowUserToResizeColumns = True,
            .AllowUserToResizeRows = False,
            .RowHeadersVisible = False,
            .SelectionMode = DataGridViewSelectionMode.FullRowSelect,
            .MultiSelect = False,
            .BorderStyle = BorderStyle.None,
            .AccessibleName = GetSurfaceTitle(_surface) & " detached grid"
        }
        ThemeService.EnableDoubleBuffering(dgvPanel)

        AddHandler dgvPanel.ColumnHeaderMouseClick, AddressOf OnGridColumnHeaderClick
        AddHandler dgvPanel.CellClick, AddressOf OnGridCellClick
        AddHandler dgvPanel.CellDoubleClick, AddressOf OnGridCellDoubleClick
        AddHandler dgvPanel.CellMouseUp, AddressOf OnGridCellMouseUp
        AddHandler dgvPanel.SelectionChanged, AddressOf OnGridSelectionChanged

        Me.Controls.Add(dgvPanel)
        Me.Controls.Add(pnlDetachedHeader)

        Me.ResumeLayout(False)
        Me.PerformLayout()
    End Sub

    Private Sub ConfigureColumns()
        dgvPanel.Columns.Clear()
        Select Case _surface
            Case DetachedPanelSurface.Projects
                AddTextColumn("colOrder", "#", 30, "Project priority order (1 runs first)")
                AddTextColumn("colKey", "Project", 110, "Registered project key (hover a row to see its folder path)")
                AddTextColumn("colRelease", "Release", 58, "Target release number currently in preparation")
                AddTextColumn("colStatus", "Status", 72, "Whether workers can pick tickets from this project (Enabled, Held, or Disabled)")
                AddButtonColumn("colActions", "Actions", "▾", 56, "Quick actions for this project")
                AddTextColumn("colQueued", "Queued", 76, "Ready tickets waiting for workers (click a cell to list them in the console)")
                For Each c In MainForm.InboxColumns
                    AddTextColumn(c.Column, c.Header, c.Width, c.HeaderTip)
                Next
                AddTextColumn("colLastBuild", "Last build", 110, "Latest recorded build version and kind for this project")
                AddTextColumn("colGithub", "GitHub", 80, "Live and in-flight GitHub release version")
                StretchColumn("colLastBuild", 96)

            Case DetachedPanelSurface.Queue
                AddTextColumn("colQNum", "#", 38, "Queue walk position (1 runs first)")
                AddTextColumn("colQRepo", "Project", 115, "Project owning this queue entry")
                AddTextColumn("colQTicket", "Ticket", 100, "Ticket ID (blank for whole-project rows; double-click to open its spec)")
                AddTextColumn("colQTitle", "Title", 260, "Short title of the queued ticket")
                AddTextColumn("colQStatus", "Status", 110, "Current ticket status")
                AddTextColumn("colQState", "State", 155, "Whether workers will pick this row next or why it waits")
                AddTextColumn("colQFrees", "Unblocks", 72, "Number of other queued tickets waiting on this ticket to finish")
                StretchColumn("colQTitle", 160)

            Case DetachedPanelSurface.Releases
                AddTextColumn("colRelRepo", "Project", 120, "Registered project key")
                AddTextColumn("colRelNum", "Release", 62, "Target release number currently in preparation")
                AddTextColumn("colRelBuild", "Last build", 145, "Latest recorded build version and kind")
                AddTextColumn("colRelBuilt", "Built", 88, "Date when the latest build was produced")
                For Each c In ReleasesSnapshot.Columns
                    AddTextColumn(c.Column, c.Header, 100, $"Live and in-flight version on {c.Header}")
                Next

            Case DetachedPanelSurface.Workers
                AddTextColumn("colSlot", "Slot", 40, "Worker slot number")
                AddTextColumn("colWorkerAgent", "Provider", 150, "AI provider and model used by this worker")
                AddTextColumn("colWorkerRepo", "Project", 95, "Project currently being worked")
                AddTextColumn("colWorkerTicket", "Ticket", 110, "Ticket ID currently being worked (double-click to open its spec)")
                AddTextColumn("colWorkerTitle", "Title", 180, "Short title of the active ticket")
                AddTextColumn("colElapsed", "Running", 68, "Elapsed time for the current pass")
                AddTextColumn("colSeen", "Last seen", 76, "Time since the worker last reported activity")
                AddTextColumn("colWorkerAlive", "State", 76, "Worker process and stop state (Alive, Draining, After pass, Dead)")
                StretchColumn("colWorkerTitle", 90)

            Case DetachedPanelSurface.Passes
                AddTextColumn("colTime", "Finished", 90, "Date and time when the pass finished")
                AddTextColumn("colPassRepo", "Project", 90, "Project of the worked ticket")
                AddTextColumn("colPassTicket", "Ticket", 100, "Ticket ID worked in this pass (double-click to open its spec)")
                AddTextColumn("colStatusMove", "Status", 180, "Ticket status before and after the pass")
                AddTextColumn("colOutcome", "Outcome", 100, "Pass result (hover a cell for the exact internal outcome code)")
                AddTextColumn("colModel", "Model", 160, "AI provider and model used (hover a cell for complexity and estimated cost)")
                AddTextColumn("colCost", "Cost", 60, "Estimated pass cost in USD")
                AddTextColumn("colDur", "Duration (s)", 80, "Pass duration in seconds")
                AddTextColumn("colExit", "Exit Code", 66, "Worker process exit code (0 means normal exit)")
        End Select
    End Sub

    Private Sub AddTextColumn(name As String, header As String, width As Integer, headerTip As String)
        dgvPanel.Columns.Add(name, header)
        Dim col = dgvPanel.Columns(name)
        col.Width = dgvPanel.LogicalToDeviceUnits(width)
        col.MinimumWidth = dgvPanel.LogicalToDeviceUnits(28)
        col.SortMode = DataGridViewColumnSortMode.Programmatic
        If headerTip <> "" Then col.ToolTipText = headerTip
    End Sub

    Private Sub AddButtonColumn(name As String, header As String, text As String, width As Integer, headerTip As String)
        Dim col As New DataGridViewButtonColumn With {
            .Name = name,
            .HeaderText = header,
            .Text = text,
            .UseColumnTextForButtonValue = True,
            .Width = dgvPanel.LogicalToDeviceUnits(width),
            .MinimumWidth = dgvPanel.LogicalToDeviceUnits(28),
            .SortMode = DataGridViewColumnSortMode.NotSortable
        }
        If headerTip <> "" Then col.ToolTipText = headerTip
        dgvPanel.Columns.Add(col)
    End Sub

    Private Sub StretchColumn(name As String, minWidth As Integer)
        If Not dgvPanel.Columns.Contains(name) Then Return
        Dim col = dgvPanel.Columns(name)
        col.MinimumWidth = dgvPanel.LogicalToDeviceUnits(minWidth)
        col.AutoSizeMode = DataGridViewAutoSizeColumnMode.Fill
    End Sub

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)
        _boldFont = New Font(dgvPanel.Font, FontStyle.Bold)

        If Not WindowManager.TryRestoreWindowLayout(Me, _windowKind, _instanceKey) Then
            UiState.ApplyWindowBoundsSafely(Me, Nothing)
        End If

        _isLoaded = True
        SyncFilterControlsFromState()
        UpdateWindowTitle()
    End Sub

    Public Sub ApplyWindowLayout(layout As WindowLayoutData) Implements IManagedWindowLayout.ApplyWindowLayout
        If layout Is Nothing Then Return
        WindowLayoutStore.ApplyGridColumns(layout, dgvPanel, GridLayoutKey(), 28)

        Dim savedSortDir = WindowLayoutStore.GetSortOrder(layout)
        If Not String.IsNullOrWhiteSpace(layout.SortColumn) AndAlso dgvPanel.Columns.Contains(layout.SortColumn) AndAlso savedSortDir <> SortOrder.None Then
            _sortColumn = layout.SortColumn.Trim()
            _sortDirection = savedSortDir
        Else
            _sortColumn = ""
            _sortDirection = SortOrder.None
        End If

        If layout.ActiveFilters IsNot Nothing Then
            If _pinnedProjectKey.Length = 0 Then
                Dim savedProject As String = ""
                If layout.ActiveFilters.TryGetValue("project", savedProject) Then
                    _projectFilter = If(savedProject, "").Trim()
                End If
            Else
                _projectFilter = _pinnedProjectKey
            End If

            Dim savedSearch As String = ""
            If layout.ActiveFilters.TryGetValue("search", savedSearch) Then
                _searchFilter = If(savedSearch, "").Trim()
            End If
        End If

        _isLinked = layout.IsLinked
        UpdateLinkToggleVisual()
        SyncFilterControlsFromState()
        UpdateSortGlyphs()
    End Sub

    Public Sub CaptureWindowLayout(layout As WindowLayoutData) Implements IManagedWindowLayout.CaptureWindowLayout
        If layout Is Nothing Then Return
        layout.IsLinked = _isLinked
        WindowLayoutStore.CaptureGridColumns(layout, dgvPanel, GridLayoutKey())

        If _sortColumn.Length > 0 AndAlso _sortDirection <> SortOrder.None Then
            layout.SortColumn = _sortColumn
            layout.SortDirection = If(_sortDirection = SortOrder.Descending, "Descending", "Ascending")
        Else
            layout.SortColumn = ""
            layout.SortDirection = ""
        End If

        If layout.ActiveFilters Is Nothing Then
            layout.ActiveFilters = New Dictionary(Of String, String)(StringComparer.Ordinal)
        End If
        layout.ActiveFilters("project") = _projectFilter
        layout.ActiveFilters("search") = _searchFilter
    End Sub

    Protected Overrides Sub OnShown(e As EventArgs)
        MyBase.OnShown(e)
        ThemeService.ApplyTheme(Me)
        UpdateLinkToggleVisual()
        AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        If _lastSnapshot IsNot Nothing Then RenderSnapshot(_lastSnapshot)
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        _boldFont?.Dispose() : _boldFont = Nothing
        _tip?.Dispose() : _tip = Nothing
        MyBase.OnFormClosed(e)
    End Sub

    Protected Overrides Sub OnKeyDown(e As KeyEventArgs)
        MyBase.OnKeyDown(e)
        If e.KeyCode = Keys.F5 Then
            _callbacks.RequestRefresh?.Invoke()
            e.Handled = True
        End If
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        ThemeService.ApplyTheme(Me)
        UpdateLinkToggleVisual()
        If _lastSnapshot IsNot Nothing Then RenderSnapshot(_lastSnapshot)
    End Sub

    Public Sub ApplySnapshot(snapshot As DashboardLiveSnapshot)
        If IsDisposed OrElse snapshot Is Nothing Then Return
        _lastSnapshot = snapshot
        If Not _isLoaded Then Return
        SyncProjectFilterOptions(snapshot)
        RenderSnapshot(snapshot)
    End Sub

    Private Sub SyncFilterControlsFromState()
        _suppressFilterEvents = True
        Try
            If txtSearchFilter.Text <> _searchFilter Then
                txtSearchFilter.Text = _searchFilter
            End If
            EnsureProjectFilterItem(_projectFilter)
            SelectProjectFilterItem(_projectFilter)
            UpdateClearFilterButton()
        Finally
            _suppressFilterEvents = False
        End Try
    End Sub

    Private Sub SyncProjectFilterOptions(snapshot As DashboardLiveSnapshot)
        Dim keys As New List(Of String)()
        Dim seen As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)

        If snapshot.Repos IsNot Nothing Then
            For Each r In snapshot.Repos
                If r IsNot Nothing AndAlso r.Key <> "" AndAlso seen.Add(r.Key) Then
                    keys.Add(r.Key)
                End If
            Next
        End If

        If _projectFilter <> "" AndAlso seen.Add(_projectFilter) Then
            keys.Add(_projectFilter)
        End If

        keys.Sort(StringComparer.OrdinalIgnoreCase)

        _suppressFilterEvents = True
        Try
            Dim needsRebuild = (cmbProjectFilter.Items.Count <> keys.Count + 1)
            If Not needsRebuild Then
                For i = 0 To keys.Count - 1
                    If Not String.Equals(CStr(cmbProjectFilter.Items(i + 1)), keys(i), StringComparison.Ordinal) Then
                        needsRebuild = True
                        Exit For
                    End If
                Next
            End If

            If needsRebuild Then
                cmbProjectFilter.Items.Clear()
                cmbProjectFilter.Items.Add(AllProjectsLabel)
                For Each k In keys
                    cmbProjectFilter.Items.Add(k)
                Next
            End If
            SelectProjectFilterItem(_projectFilter)
        Finally
            _suppressFilterEvents = False
        End Try
    End Sub

    Private Sub EnsureProjectFilterItem(projectKey As String)
        If String.IsNullOrWhiteSpace(projectKey) Then Return
        For i = 1 To cmbProjectFilter.Items.Count - 1
            If String.Equals(CStr(cmbProjectFilter.Items(i)), projectKey, StringComparison.OrdinalIgnoreCase) Then
                Return
            End If
        Next
        cmbProjectFilter.Items.Add(projectKey)
    End Sub

    Private Sub SelectProjectFilterItem(projectKey As String)
        If String.IsNullOrWhiteSpace(projectKey) Then
            If cmbProjectFilter.SelectedIndex <> 0 Then cmbProjectFilter.SelectedIndex = 0
            Return
        End If
        For i = 1 To cmbProjectFilter.Items.Count - 1
            If String.Equals(CStr(cmbProjectFilter.Items(i)), projectKey, StringComparison.OrdinalIgnoreCase) Then
                If cmbProjectFilter.SelectedIndex <> i Then cmbProjectFilter.SelectedIndex = i
                Return
            End If
        Next
        cmbProjectFilter.Items.Add(projectKey)
        cmbProjectFilter.SelectedIndex = cmbProjectFilter.Items.Count - 1
    End Sub

    Private Sub OnProjectFilterChanged(sender As Object, e As EventArgs)
        If _suppressFilterEvents Then Return
        If cmbProjectFilter.SelectedIndex <= 0 Then
            _projectFilter = ""
        Else
            _projectFilter = If(cmbProjectFilter.SelectedItem?.ToString(), "").Trim()
        End If
        UpdateClearFilterButton()
        UpdateWindowTitle()
        If _lastSnapshot IsNot Nothing Then RenderSnapshot(_lastSnapshot)
    End Sub

    Private Sub OnSearchFilterChanged(sender As Object, e As EventArgs)
        If _suppressFilterEvents Then Return
        _searchFilter = txtSearchFilter.Text.Trim()
        UpdateClearFilterButton()
        If _lastSnapshot IsNot Nothing Then RenderSnapshot(_lastSnapshot)
    End Sub

    Private Sub OnClearFilterClick(sender As Object, e As EventArgs)
        _projectFilter = ""
        _searchFilter = ""
        SyncFilterControlsFromState()
        UpdateWindowTitle()
        If _lastSnapshot IsNot Nothing Then RenderSnapshot(_lastSnapshot)
    End Sub

    Private Sub UpdateClearFilterButton()
        btnClearFilter.Enabled = (_projectFilter.Length > 0 OrElse _searchFilter.Length > 0)
    End Sub

    Private Sub UpdateWindowTitle()
        Dim baseTitle = GetSurfaceTitle(_surface)
        Dim linkSuffix = If(_isLinked, " [Linked]", "")
        Dim nextTitle = If(_projectFilter.Length > 0, $"{baseTitle} ({_projectFilter}){linkSuffix} - PQShell", $"{baseTitle}{linkSuffix} - PQShell")
        If Not String.Equals(Me.Text, nextTitle, StringComparison.Ordinal) Then
            Me.Text = nextTitle
        End If
    End Sub

    Private Sub OnLinkToggleClick(sender As Object, e As EventArgs)
        SetLinkedState(Not _isLinked, syncFromBus:=True)
    End Sub

    Private Sub SetLinkedState(linked As Boolean, syncFromBus As Boolean)
        _isLinked = linked
        UpdateLinkToggleVisual()
        UpdateWindowTitle()
        If linked AndAlso syncFromBus AndAlso _callbacks.SelectionBus IsNot Nothing Then
            _callbacks.SelectionBus.SyncParticipant(Me)
        End If
    End Sub

    Private Sub UpdateLinkToggleVisual()
        SelectionLinkUi.ApplyToggleVisual(btnLinkToggle, _isLinked, _tip)
    End Sub

    Public Sub ApplyLinkedSelection(selection As SelectionLinkEventArgs) Implements ISelectionLinkParticipant.ApplyLinkedSelection
        If IsDisposed OrElse Not _isLinked OrElse selection Is Nothing Then Return
        If String.Equals(selection.SourceWindowId, SelectionWindowId, StringComparison.OrdinalIgnoreCase) Then Return
        Dim projectKey = If(selection.ProjectKey, "").Trim()
        Dim ticketId = If(selection.TicketId, "").Trim()
        If projectKey.Length = 0 AndAlso ticketId.Length = 0 Then Return

        _suppressLinkBroadcast = True
        Try
            Dim filterChanged = False
            If projectKey.Length > 0 Then
                If _surface = DetachedPanelSurface.Queue OrElse _surface = DetachedPanelSurface.Workers OrElse _surface = DetachedPanelSurface.Passes Then
                    filterChanged = Not String.Equals(_projectFilter, projectKey, StringComparison.OrdinalIgnoreCase)
                    _projectFilter = projectKey
                ElseIf _projectFilter.Length > 0 AndAlso Not String.Equals(_projectFilter, projectKey, StringComparison.OrdinalIgnoreCase) Then
                    _projectFilter = projectKey
                    filterChanged = True
                End If
            End If
            If _isLoaded Then
                SyncFilterControlsFromState()
                UpdateWindowTitle()
                If filterChanged AndAlso _lastSnapshot IsNot Nothing Then RenderSnapshot(_lastSnapshot)
                SelectMatchingRow(projectKey, ticketId)
            End If
        Finally
            _suppressLinkBroadcast = False
        End Try
    End Sub

    Private Sub SelectMatchingRow(projectKey As String, ticketId As String)
        Dim exactIdx = -1, ticketIdx = -1, repoIdx = -1
        For i = 0 To dgvPanel.Rows.Count - 1
            Dim entry = TryCast(dgvPanel.Rows(i).Tag, DetachedRowEntry)
            If entry Is Nothing Then Continue For
            Dim repoMatch = projectKey.Length > 0 AndAlso String.Equals(entry.RepoKey, projectKey, StringComparison.OrdinalIgnoreCase)
            Dim ticketMatch = ticketId.Length > 0 AndAlso String.Equals(entry.TicketId, ticketId, StringComparison.OrdinalIgnoreCase)
            If repoMatch AndAlso ticketMatch Then
                exactIdx = i : Exit For
            ElseIf ticketMatch AndAlso ticketIdx < 0 Then
                ticketIdx = i
            ElseIf repoMatch AndAlso repoIdx < 0 Then
                repoIdx = i
            End If
        Next
        Dim targetIdx = If(exactIdx >= 0, exactIdx, If(ticketIdx >= 0, ticketIdx, repoIdx))
        If targetIdx < 0 Then Return
        dgvPanel.ClearSelection()
        dgvPanel.Rows(targetIdx).Selected = True
        Try
            Dim firstVisible = dgvPanel.Rows(targetIdx).Cells.Cast(Of DataGridViewCell)().FirstOrDefault(Function(c) c.Visible)
            If firstVisible IsNot Nothing Then dgvPanel.CurrentCell = firstVisible
            dgvPanel.FirstDisplayedScrollingRowIndex = targetIdx
        Catch
        End Try
    End Sub

    Private Sub OnGridColumnHeaderClick(sender As Object, e As DataGridViewCellMouseEventArgs)
        If e.ColumnIndex < 0 OrElse e.ColumnIndex >= dgvPanel.Columns.Count Then Return
        Dim col = dgvPanel.Columns(e.ColumnIndex)
        If col.SortMode = DataGridViewColumnSortMode.NotSortable Then Return

        If String.Equals(_sortColumn, col.Name, StringComparison.Ordinal) Then
            Select Case _sortDirection
                Case SortOrder.Ascending
                    _sortDirection = SortOrder.Descending
                Case SortOrder.Descending
                    _sortColumn = ""
                    _sortDirection = SortOrder.None
                Case Else
                    _sortDirection = SortOrder.Ascending
            End Select
        Else
            _sortColumn = col.Name
            _sortDirection = SortOrder.Ascending
        End If

        UpdateSortGlyphs()
        If _lastSnapshot IsNot Nothing Then RenderSnapshot(_lastSnapshot)
    End Sub

    Private Sub UpdateSortGlyphs()
        For Each col As DataGridViewColumn In dgvPanel.Columns
            If String.Equals(col.Name, _sortColumn, StringComparison.Ordinal) AndAlso _sortDirection <> SortOrder.None Then
                col.HeaderCell.SortGlyphDirection = _sortDirection
            Else
                col.HeaderCell.SortGlyphDirection = SortOrder.None
            End If
        Next
    End Sub

    Private Shared Function BuildDetachedRenderSignature(filtered As List(Of DetachedRowEntry), columns As DataGridViewColumnCollection, isDarkNow As Boolean, sortColumn As String, sortDirection As SortOrder, projectFilter As String, searchFilter As String, countText As String) As String
        Dim sb As New StringBuilder()
        sb.Append(If(isDarkNow, "D", "L")).Append("|"c).Append(sortColumn).Append(":"c).Append(CInt(sortDirection)).Append("|"c).Append(projectFilter).Append("|"c).Append(searchFilter).Append("|"c).Append(countText).Append("|"c)
        For Each entry In filtered
            sb.Append(entry.RowKey).Append(":"c).Append(entry.SecondaryKey).Append(":"c).Append(If(entry.RowBold, "B", "")).Append(":"c).Append(If(entry.RowForeColor.HasValue, entry.RowForeColor.Value.ToArgb().ToString(CultureInfo.InvariantCulture), "")).Append("|"c)
            For i = 0 To columns.Count - 1
                Dim colName = columns(i).Name
                Dim val As Object = Nothing
                If entry.Cells.TryGetValue(colName, val) AndAlso val IsNot Nothing Then sb.Append(Convert.ToString(val, CultureInfo.InvariantCulture))
                Dim cVal As Color
                If entry.CellForeColors.TryGetValue(colName, cVal) Then sb.Append("#f").Append(cVal.ToArgb().ToString(CultureInfo.InvariantCulture))
                If entry.CellBackColors.TryGetValue(colName, cVal) Then sb.Append("#b").Append(cVal.ToArgb().ToString(CultureInfo.InvariantCulture))
                If entry.CellBoldColumns.Contains(colName) Then sb.Append("#B")
                sb.Append(","c)
            Next
            sb.Append(";"c)
        Next
        Return sb.ToString()
    End Function

    Private Sub RenderSnapshot(snapshot As DashboardLiveSnapshot)
        If IsDisposed OrElse _isRendering Then Return
        _isRendering = True
        Try
            Dim p = ThemeService.Palette, isDarkNow = ThemeService.IsDark
            Dim allEntries = BuildEntries(snapshot, p, isDarkNow)
            Dim filtered = allEntries.Where(Function(entry) MatchesFilters(entry)).ToList()
            If _sortColumn.Length > 0 AndAlso _sortDirection <> SortOrder.None AndAlso dgvPanel.Columns.Contains(_sortColumn) Then
                filtered.Sort(Function(a, b) CompareEntries(a, b, _sortColumn, _sortDirection))
            End If
            Dim countText = If(filtered.Count = allEntries.Count, $"{filtered.Count} row(s)", $"{filtered.Count} of {allEntries.Count} row(s)")
            Dim renderSig = BuildDetachedRenderSignature(filtered, dgvPanel.Columns, isDarkNow, _sortColumn, _sortDirection, _projectFilter, _searchFilter, countText)
            If String.Equals(renderSig, _lastRenderSig, StringComparison.Ordinal) AndAlso dgvPanel.Rows.Count = filtered.Count Then
                ApplyDynamicColumnVisibility(snapshot) : Return
            End If
            _lastRenderSig = renderSig
            Dim sameKeys = (dgvPanel.Rows.Count = filtered.Count)
            If sameKeys Then
                For i = 0 To filtered.Count - 1
                    Dim existing = TryCast(dgvPanel.Rows(i).Tag, DetachedRowEntry)
                    If existing Is Nothing OrElse Not String.Equals(existing.RowKey, filtered(i).RowKey, StringComparison.Ordinal) OrElse Not String.Equals(existing.SecondaryKey, filtered(i).SecondaryKey, StringComparison.Ordinal) Then
                        sameKeys = False : Exit For
                    End If
                Next
            End If
            If sameKeys Then
                For i = 0 To filtered.Count - 1
                    Dim row = dgvPanel.Rows(i) : row.Tag = filtered(i) : ApplyEntryToRow(row, filtered(i))
                Next
            Else
                Dim state = SaveGridState()
                ThemeService.BeginControlUpdate(dgvPanel) : dgvPanel.SuspendLayout()
                Try
                    dgvPanel.Rows.Clear()
                    For Each entry In filtered
                        Dim values = New Object(dgvPanel.Columns.Count - 1) {}
                        For i = 0 To dgvPanel.Columns.Count - 1
                            Dim val As Object = Nothing
                            values(i) = If(entry.Cells.TryGetValue(dgvPanel.Columns(i).Name, val) AndAlso val IsNot Nothing, val, "")
                        Next
                        Dim row = dgvPanel.Rows(dgvPanel.Rows.Add(values)) : row.Tag = entry
                        ApplyEntryToRow(row, entry, valuesAlreadySet:=True)
                    Next
                    RestoreGridState(state)
                Finally
                    dgvPanel.ResumeLayout() : ThemeService.EndControlUpdate(dgvPanel)
                End Try
            End If
            ApplyDynamicColumnVisibility(snapshot) : UpdateSortGlyphs()
            Dim summaryText = $"{countText} | live {snapshot.CapturedAt:HH:mm:ss}"
            If Not String.Equals(lblSubSummary.Text, summaryText, StringComparison.Ordinal) Then lblSubSummary.Text = summaryText
            If lblSubSummary.ForeColor <> p.TextMuted Then lblSubSummary.ForeColor = p.TextMuted
            UpdateWindowTitle()
        Finally
            _isRendering = False
        End Try
    End Sub

    Private Sub ApplyEntryToRow(row As DataGridViewRow, entry As DetachedRowEntry, Optional valuesAlreadySet As Boolean = False)
        Dim desiredRowFore = If(entry.RowForeColor.HasValue, entry.RowForeColor.Value, Color.Empty)
        Dim desiredRowFont = If(entry.RowBold AndAlso _boldFont IsNot Nothing, _boldFont, Nothing)
        If row.DefaultCellStyle.ForeColor <> desiredRowFore Then row.DefaultCellStyle.ForeColor = desiredRowFore
        If row.DefaultCellStyle.Font IsNot desiredRowFont Then row.DefaultCellStyle.Font = desiredRowFont
        For i = 0 To dgvPanel.Columns.Count - 1
            Dim colName = dgvPanel.Columns(i).Name, cell = row.Cells(i)
            If Not valuesAlreadySet Then
                Dim val As Object = Nothing
                If Not entry.Cells.TryGetValue(colName, val) OrElse val Is Nothing Then val = ""
                If Not Object.Equals(cell.Value, val) Then cell.Value = val
            End If
            Dim tip As String = "" : entry.CellTips.TryGetValue(colName, tip)
            If Not String.Equals(cell.ToolTipText, If(tip, ""), StringComparison.Ordinal) Then cell.ToolTipText = If(tip, "")
            Dim fc As Color = Color.Empty, bc As Color = Color.Empty, sbc As Color = Color.Empty, sfc As Color = Color.Empty
            entry.CellForeColors.TryGetValue(colName, fc) : entry.CellBackColors.TryGetValue(colName, bc)
            entry.CellSelBackColors.TryGetValue(colName, sbc) : entry.CellSelForeColors.TryGetValue(colName, sfc)
            If cell.Style.ForeColor <> fc Then cell.Style.ForeColor = fc
            If cell.Style.BackColor <> bc Then cell.Style.BackColor = bc
            If cell.Style.SelectionBackColor <> sbc Then cell.Style.SelectionBackColor = sbc
            If cell.Style.SelectionForeColor <> sfc Then cell.Style.SelectionForeColor = sfc
            Dim cellFont = If(_boldFont IsNot Nothing AndAlso entry.CellBoldColumns.Contains(colName), _boldFont, Nothing)
            If cell.Style.Font IsNot cellFont Then cell.Style.Font = cellFont
        Next
    End Sub

    Private Sub ApplyDynamicColumnVisibility(snapshot As DashboardLiveSnapshot)
        If _surface = DetachedPanelSurface.Workers AndAlso dgvPanel.Columns.Contains("colWorkerAlive") Then
            Dim stopInfo = snapshot.StopInfo
            Dim anyDeadOrStopping = snapshot.Workers IsNot Nothing AndAlso snapshot.Workers.Any(Function(w) Not w.Alive OrElse PortfolioState.GetEffectiveWorkerStopLevel(stopInfo, w) <> "")
            If dgvPanel.Columns("colWorkerAlive").Visible <> anyDeadOrStopping Then dgvPanel.Columns("colWorkerAlive").Visible = anyDeadOrStopping
        ElseIf _surface = DetachedPanelSurface.Passes AndAlso dgvPanel.Columns.Contains("colExit") Then
            Dim anyBadExit = snapshot.Passes IsNot Nothing AndAlso snapshot.Passes.Any(Function(pass) pass.ExitCode <> 0)
            If dgvPanel.Columns("colExit").Visible <> anyBadExit Then dgvPanel.Columns("colExit").Visible = anyBadExit
        End If
    End Sub

    Private Function MatchesFilters(entry As DetachedRowEntry) As Boolean
        If _projectFilter.Length > 0 AndAlso Not String.Equals(entry.RepoKey, _projectFilter, StringComparison.OrdinalIgnoreCase) Then Return False
        If _searchFilter.Length > 0 AndAlso entry.SearchText.IndexOf(_searchFilter, StringComparison.OrdinalIgnoreCase) < 0 Then Return False
        Return True
    End Function

    Private Shared Function CompareEntries(a As DetachedRowEntry, b As DetachedRowEntry, columnName As String, direction As SortOrder) As Integer
        Dim va As Object = Nothing
        Dim vb As Object = Nothing
        If Not a.SortValues.TryGetValue(columnName, va) Then a.Cells.TryGetValue(columnName, va)
        If Not b.SortValues.TryGetValue(columnName, vb) Then b.Cells.TryGetValue(columnName, vb)

        Dim cmp As Integer
        If va Is Nothing AndAlso vb Is Nothing Then
            cmp = 0
        ElseIf va Is Nothing Then
            cmp = -1
        ElseIf vb Is Nothing Then
            cmp = 1
        ElseIf TypeOf va Is IComparable AndAlso TypeOf vb Is IComparable AndAlso va.GetType() Is vb.GetType() Then
            cmp = DirectCast(va, IComparable).CompareTo(vb)
        Else
            Dim sa = Convert.ToString(va, CultureInfo.InvariantCulture)
            Dim sb = Convert.ToString(vb, CultureInfo.InvariantCulture)
            cmp = StringComparer.OrdinalIgnoreCase.Compare(sa, sb)
        End If

        If cmp = 0 Then
            cmp = StringComparer.OrdinalIgnoreCase.Compare(a.RowKey & "|" & a.SecondaryKey, b.RowKey & "|" & b.SecondaryKey)
        End If
        Return If(direction = SortOrder.Descending, -cmp, cmp)
    End Function

    Private Function BuildEntries(snapshot As DashboardLiveSnapshot, p As ThemePalette, isDarkNow As Boolean) As List(Of DetachedRowEntry)
        Select Case _surface
            Case DetachedPanelSurface.Projects : Return BuildProjectEntries(snapshot, p, isDarkNow)
            Case DetachedPanelSurface.Queue : Return BuildQueueEntries(snapshot, p)
            Case DetachedPanelSurface.Releases : Return BuildReleaseEntries(snapshot, p)
            Case DetachedPanelSurface.Workers : Return BuildWorkerEntries(snapshot, p)
            Case DetachedPanelSurface.Passes : Return BuildPassEntries(snapshot, p)
            Case Else : Return New List(Of DetachedRowEntry)()
        End Select
    End Function

    Private Function BuildProjectEntries(snapshot As DashboardLiveSnapshot, p As ThemePalette, isDarkNow As Boolean) As List(Of DetachedRowEntry)
        Dim entries As New List(Of DetachedRowEntry)()
        If snapshot.Repos Is Nothing Then Return entries

        Dim releaseMap = BuildReleaseMap(snapshot.Releases)
        Dim order = 0
        For Each r In snapshot.Repos
            If r Is Nothing Then Continue For
            order += 1
            Dim baseStatusText = If(r.IsHeld, If(r.RegistryHold, "Held (reg)", "Held"), If(r.Enabled, "Enabled", "Disabled"))
            Dim statusText = If(r.ReleasePrepOpen, $"{baseStatusText} (prep: {r.ReleasePrepPhase})", If(r.ReleasePrepWarning <> "", $"{baseStatusText} (prep!)", baseStatusText))
            Dim queuedText = ""
            If r.RunnableRows > 0 AndAlso r.IdleRows > 0 Then
                queuedText = $"{r.RunnableRows} (+{r.IdleRows} idle)"
            ElseIf r.IdleRows > 0 Then
                queuedText = $"0 ({r.IdleRows} idle)"
            ElseIf r.RunnableRows > 0 Then
                queuedText = CStr(r.RunnableRows)
            End If

            Dim entry As New DetachedRowEntry With {
                .RowKey = r.Key,
                .RepoKey = r.Key,
                .Tag = r
            }
            entry.Cells("colOrder") = order
            entry.SortValues("colOrder") = order
            entry.CellTips("colOrder") = $"rank {r.Rank}"

            entry.Cells("colKey") = r.Key
            entry.CellTips("colKey") = r.Path

            If r.CurrentRelease <> "" Then
                entry.Cells("colRelease") = r.CurrentRelease
                entry.CellTips("colRelease") = $"Current release in preparation: {r.CurrentRelease} (current-next-release in {PortfolioState.GetTicketQueuePath(r)})"
            Else
                entry.Cells("colRelease") = "-"
                entry.CellTips("colRelease") = $"No numeric current-next-release marker in {PortfolioState.GetTicketQueuePath(r)}"
                entry.CellForeColors("colRelease") = p.TextMuted
            End If

            entry.Cells("colStatus") = statusText
            If r.IsHeld Then
                entry.CellBackColors("colStatus") = If(isDarkNow, MainForm.HeldDarkBack, MainForm.HeldLightBack)
                entry.CellForeColors("colStatus") = If(isDarkNow, MainForm.HeldDarkFore, MainForm.HeldLightFore)
                entry.CellSelBackColors("colStatus") = If(isDarkNow, MainForm.HeldDarkSelBack, MainForm.HeldLightSelBack)
                entry.CellSelForeColors("colStatus") = If(isDarkNow, MainForm.HeldDarkSelFore, MainForm.HeldLightSelFore)
                entry.CellBoldColumns.Add("colStatus")
            ElseIf Not r.Enabled Then
                entry.CellForeColors("colStatus") = p.TextMuted
            Else
                entry.CellForeColors("colStatus") = p.StatusSuccess
            End If
            If r.Enabled AndAlso String.IsNullOrWhiteSpace(r.PermissionMode) Then
                entry.CellForeColors("colStatus") = p.StatusDanger
                entry.CellTips("colStatus") = "No permission mode is configured; worker start refuses. Set permissionMode in the registry."
            ElseIf r.ReleasePrepOpen Then
                Dim frozenNote = If(r.ReleasePrepPhase = "window-freeze" OrElse r.ReleasePrepPhase = "docs" OrElse r.ReleasePrepPhase = "gate", "; window freeze active", "")
                entry.CellTips("colStatus") = $"Release preparation open (phase: {r.ReleasePrepPhase}{frozenNote})"
            ElseIf r.ReleasePrepWarning <> "" Then
                entry.CellTips("colStatus") = r.ReleasePrepWarning
            End If

            entry.Cells("colActions") = "▾"
            entry.CellTips("colActions") = $"Actions for '{r.Key}': Quiz, New spec, Ticket queue, Explorer, VS Code, Claude, Hold/Release, Start worker"

            entry.Cells("colQueued") = queuedText
            entry.SortValues("colQueued") = r.RunnableRows
            If r.RunnableRows = 0 AndAlso r.IdleRows > 0 Then
                entry.CellForeColors("colQueued") = p.StatusWarning
            End If
            entry.CellTips("colQueued") = $"{r.RunnableRows} the runner would take, of {r.QueuedRows} rows in the queue file (blocked, idle-held, held and unknown rows are not taken)" &
                If(r.IdleRows > 0, $"; {r.IdleRows} idle-held: passed over until edited or moved (click cell to list in console)", "")

            Dim inbox = snapshot.Inbox
            Dim placeholder As String = Nothing
            Dim reason As String = Nothing
            If inbox Is Nothing Then
                placeholder = ".."
                reason = "Loading project counts.."
            ElseIf Not inbox.Ok Then
                placeholder = "!"
                reason = $"Could not load counts: {inbox.ErrorText}"
            ElseIf inbox.Skipped.ContainsKey(r.Key) Then
                placeholder = "-"
                reason = $"Skipped while reading counts: {inbox.Skipped(r.Key)}"
            End If

            For Each c In MainForm.InboxColumns
                If placeholder IsNot Nothing Then
                    entry.Cells(c.Column) = placeholder : entry.SortValues(c.Column) = -1 : entry.CellTips(c.Column) = reason
                    entry.CellForeColors(c.Column) = If(placeholder = "!", p.StatusWarning, p.TextMuted)
                Else
                    Dim n = inbox.Tickets(r.Key, c.Kind).Count
                    Dim unaccCount = If(c.Kind = "chain", inbox.UnacceptedFor(r.Key).Count, 0)
                    entry.SortValues(c.Column) = n + unaccCount
                    entry.Cells(c.Column) = If(n > 0 AndAlso unaccCount > 0, $"{n}+{unaccCount}", If(n > 0, CStr(n), If(unaccCount > 0, $"+{unaccCount}", "")))
                    Dim tip = $"{n} {c.Meaning}" & If(unaccCount > 0, $"; +{unaccCount} held only by unaccepted Implemented blocker(s)", "") & $"; read {inbox.ReadAt:HH:mm:ss}"
                    If n > 0 OrElse unaccCount > 0 Then
                        tip &= " - click to list them in the console"
                        entry.CellForeColors(c.Column) = p.StatusWarning
                    End If
                    entry.CellTips(c.Column) = tip
                End If
            Next

            FillProjectReleaseEntry(entry, snapshot.Releases, releaseMap, r.Key, p)
            entry.SearchText = $"{r.Key} {r.CurrentRelease} {statusText} {queuedText} {entry.Cells("colLastBuild")} {entry.Cells("colGithub")}"
            entries.Add(entry)
        Next
        Return entries
    End Function

    Private Shared Sub FillProjectReleaseEntry(entry As DetachedRowEntry, releases As ReleasesSnapshot, releaseMap As Dictionary(Of String, ReleaseRepo), repoKey As String, p As ThemePalette)
        If releases Is Nothing OrElse Not releases.Ok Then
            Dim isLoading = (releases Is Nothing)
            Dim placeholder = If(isLoading, "..", "!"), color = If(isLoading, p.TextMuted, p.StatusWarning)
            Dim reason = If(isLoading, "Loading release information..", $"Could not load release information: {releases.ErrorText}")
            entry.Cells("colLastBuild") = placeholder : entry.CellTips("colLastBuild") = reason : entry.CellForeColors("colLastBuild") = color
            entry.Cells("colGithub") = placeholder : entry.CellTips("colGithub") = reason : entry.CellForeColors("colGithub") = color
            Return
        End If
        Dim rel As ReleaseRepo = Nothing
        If releaseMap Is Nothing OrElse Not releaseMap.TryGetValue(repoKey, rel) Then
            entry.Cells("colLastBuild") = "" : entry.CellTips("colLastBuild") = "not listed in 'pq releases'"
            entry.Cells("colGithub") = "" : entry.CellTips("colGithub") = "not listed in 'pq releases'"
            Return
        End If
        If rel.ErrorText <> "" Then
            entry.Cells("colLastBuild") = "error" : entry.CellTips("colLastBuild") = rel.ErrorText : entry.CellForeColors("colLastBuild") = p.StatusDanger
            entry.Cells("colGithub") = "" : entry.CellTips("colGithub") = rel.ErrorText
            Return
        End If
        If Not rel.HasLedger Then
            Dim noLedgerTip = $"no {rel.Dir} folder - run 'release-ledger init' in that project"
            entry.Cells("colLastBuild") = "" : entry.CellTips("colLastBuild") = noLedgerTip
            entry.Cells("colGithub") = "" : entry.CellTips("colGithub") = noLedgerTip
            Return
        End If
        entry.Cells("colLastBuild") = If(rel.LastBuild <> "", rel.LastBuild, "-")
        entry.CellTips("colLastBuild") = MainForm.BuildReleaseBuildTooltip(rel)
        If rel.Unpublished.Count > 0 Then
            entry.CellForeColors("colLastBuild") = p.StatusWarning
        ElseIf rel.LastBuild = "" Then
            entry.CellForeColors("colLastBuild") = p.TextMuted
        End If
        Dim gh As ReleaseCell = Nothing
        If rel.Cells.TryGetValue("github", gh) Then
            entry.Cells("colGithub") = gh.Text : entry.CellTips("colGithub") = gh.Tip : entry.CellForeColors("colGithub") = MainForm.ReleaseSeverityColor(gh.Severity, p)
        Else
            entry.Cells("colGithub") = "" : entry.CellTips("colGithub") = "no github channel declared in channels.json"
        End If
    End Sub

    Private Function BuildQueueEntries(snapshot As DashboardLiveSnapshot, p As ThemePalette) As List(Of DetachedRowEntry)
        Dim entries As New List(Of DetachedRowEntry)()
        Dim walkNow = If(snapshot.Walk IsNot Nothing AndAlso snapshot.Walk.Ok, snapshot.Walk, Nothing)

        If walkNow IsNot Nothing Then
            For Each w In walkNow.Rows
                Dim entry As New DetachedRowEntry With {.RowKey = w.Repo, .SecondaryKey = w.Id, .RepoKey = w.Repo, .TicketId = w.Id, .Tag = w}
                entry.Cells("colQNum") = w.N : entry.SortValues("colQNum") = w.N
                entry.Cells("colQRepo") = w.Repo : entry.Cells("colQTicket") = w.Id
                entry.Cells("colQTitle") = w.Title : entry.Cells("colQStatus") = w.Status
                entry.Cells("colQState") = w.StateText : entry.Cells("colQFrees") = If(w.Frees > 0, CStr(w.Frees), "") : entry.SortValues("colQFrees") = w.Frees
                If w.Kind <> "ticket" Then entry.CellTips("colQTicket") = "a project row: the project's own next ticket - no single spec to open"
                If w.Frees > 0 Then entry.CellTips("colQFrees") = $"{w.Frees} row(s) of the queue wait on it, directly or through others"
                If w.State = "planned" Then
                    entry.RowForeColor = p.StatusSuccess
                ElseIf w.Muted Then
                    entry.RowForeColor = p.TextMuted
                End If
                entry.SearchText = $"{w.Repo} {w.Id} {w.Title} {w.Status} {w.StateText}"
                entries.Add(entry)
            Next
        ElseIf snapshot.Queue IsNot Nothing Then
            Dim n = 0
            For Each q In snapshot.Queue.Rows.Select(Function(r) (Row:=r, Held:=False)).Concat(snapshot.Queue.Held.Select(Function(r) (Row:=r, Held:=True)))
                n += 1
                Dim idText = If(q.Row.Id, ""), stateText = If(q.Held, "held (row)", "loading plan..")
                Dim entry As New DetachedRowEntry With {.RowKey = q.Row.Repo, .SecondaryKey = idText, .RepoKey = q.Row.Repo, .TicketId = idText, .Tag = q.Row}
                entry.Cells("colQNum") = n : entry.SortValues("colQNum") = n
                entry.Cells("colQRepo") = q.Row.Repo : entry.Cells("colQTicket") = idText
                entry.Cells("colQTitle") = "" : entry.Cells("colQStatus") = q.Row.Status
                entry.Cells("colQState") = stateText : entry.Cells("colQFrees") = "" : entry.SortValues("colQFrees") = 0
                If q.Row.Id Is Nothing Then entry.CellTips("colQTicket") = "a project row: every ticket of the project, in its own order - no single spec to open"
                If q.Held Then entry.RowForeColor = p.TextMuted
                entry.SearchText = $"{q.Row.Repo} {idText} {q.Row.Status} {stateText}"
                entries.Add(entry)
            Next
        End If
        Return entries
    End Function

    Private Function BuildReleaseEntries(snapshot As DashboardLiveSnapshot, p As ThemePalette) As List(Of DetachedRowEntry)
        Dim entries As New List(Of DetachedRowEntry)()
        If snapshot.Releases Is Nothing OrElse Not snapshot.Releases.Ok Then Return entries
        For Each r In snapshot.Releases.Repos
            Dim entry As New DetachedRowEntry With {.RowKey = r.Key, .RepoKey = r.Key, .Tag = r}
            entry.Cells("colRelRepo") = r.Key
            Dim relNum = PortfolioState.GetCurrentRelease(r.Path)
            If relNum <> "" Then
                entry.Cells("colRelNum") = relNum : entry.CellTips("colRelNum") = $"Current release in preparation: {relNum} (current-next-release)"
            Else
                entry.Cells("colRelNum") = "-" : entry.CellTips("colRelNum") = "No numeric current-next-release marker" : entry.CellForeColors("colRelNum") = p.TextMuted
            End If
            Dim sbSearch As New StringBuilder()
            sbSearch.Append(r.Key).Append(" "c).Append(relNum)
            If r.ErrorText <> "" Then
                entry.Cells("colRelBuild") = "error" : entry.CellTips("colRelBuild") = r.ErrorText : entry.CellForeColors("colRelBuild") = p.StatusDanger
                sbSearch.Append(" error ").Append(r.ErrorText)
            ElseIf Not r.HasLedger Then
                entry.Cells("colRelBuild") = "no ledger" : entry.CellTips("colRelBuild") = $"no {r.Dir} folder - run 'release-ledger init' in that project (its adoption ticket)"
                entry.RowForeColor = p.TextMuted : sbSearch.Append(" no ledger")
            Else
                Dim lastBuild = If(r.LastBuild <> "", r.LastBuild, "-")
                entry.Cells("colRelBuild") = lastBuild : entry.Cells("colRelBuilt") = r.LastBuildAt
                If r.Unpublished.Count > 0 Then entry.CellForeColors("colRelBuild") = p.StatusWarning
                entry.CellTips("colRelBuild") = MainForm.BuildReleaseBuildTooltip(r)
                sbSearch.Append(" "c).Append(lastBuild).Append(" "c).Append(r.LastBuildAt)
                For Each c In ReleasesSnapshot.Columns
                    Dim cell As ReleaseCell = Nothing
                    If Not r.Cells.TryGetValue(c.Kind, cell) Then Continue For
                    entry.Cells(c.Column) = cell.Text : entry.CellTips(c.Column) = cell.Tip
                    entry.CellForeColors(c.Column) = MainForm.ReleaseSeverityColor(cell.Severity, p)
                    sbSearch.Append(" "c).Append(cell.Text)
                Next
            End If
            entry.SearchText = sbSearch.ToString()
            entries.Add(entry)
        Next
        Return entries
    End Function

    Private Function BuildWorkerEntries(snapshot As DashboardLiveSnapshot, p As ThemePalette) As List(Of DetachedRowEntry)
        Dim entries As New List(Of DetachedRowEntry)()
        If snapshot.Workers Is Nothing Then Return entries
        Dim stopInfo = snapshot.StopInfo
        For Each w In snapshot.Workers
            If w Is Nothing Then Continue For
            Dim repoText = w.Repository, ticketText = w.Ticket
            If repoText = "" AndAlso w.DrainCarry <> "" Then
                Dim colon = w.DrainCarry.IndexOf(":"c)
                If colon > 0 Then repoText = w.DrainCarry.Substring(0, colon) : ticketText = w.DrainCarry.Substring(colon + 1)
            End If
            Dim idle = w.Alive AndAlso repoText = ""
            Dim pinLabel = PortfolioState.FormatWorkerPinLabel(w)
            Dim titleText = If(idle, "idle - waiting for work", w.Title), seenText = w.LastSeenText.Replace("last seen ", "")
            If pinLabel <> "" Then
                titleText = If(titleText <> "", $"{pinLabel} - {titleText}", pinLabel)
            End If
            Dim agentModel = MainForm.FormatAgentModel(w.Agent, w.Model)
            Dim effectiveStop = PortfolioState.GetEffectiveWorkerStopLevel(stopInfo, w)
            Dim stopLabel = PortfolioState.FormatWorkerStopLabel(effectiveStop)
            Dim aliveText = If(Not w.Alive, "Dead", If(stopLabel <> "", stopLabel, "Alive"))
            Dim entry As New DetachedRowEntry With {.RowKey = CStr(w.Slot), .RepoKey = repoText, .TicketId = ticketText, .Tag = w}
            entry.Cells("colSlot") = w.Slot : entry.SortValues("colSlot") = w.Slot : entry.CellTips("colSlot") = $"PID {w.Pid}"
            entry.Cells("colWorkerAgent") = agentModel : entry.Cells("colWorkerRepo") = repoText
            entry.Cells("colWorkerTicket") = ticketText : entry.Cells("colWorkerTitle") = titleText
            entry.Cells("colElapsed") = w.Elapsed : entry.Cells("colSeen") = seenText : entry.Cells("colWorkerAlive") = aliveText
            If pinLabel <> "" Then entry.CellTips("colWorkerTitle") = pinLabel
            If w.Alive AndAlso effectiveStop <> "" Then
                Dim stopTip = If(effectiveStop = "drain", $"Worker #{w.Slot} will finish its current ticket and exit without taking another one",
                    If(effectiveStop = "pass", $"Worker #{w.Slot} will exit after its current pass",
                    If(effectiveStop = "halt", $"Worker #{w.Slot} is halting immediately", $"Worker #{w.Slot} is being force-killed")))
                entry.CellTips("colWorkerAlive") = If(pinLabel <> "", stopTip & Environment.NewLine & pinLabel, stopTip)
            ElseIf pinLabel <> "" Then
                entry.CellTips("colWorkerAlive") = pinLabel
            End If
            If w.Alive AndAlso effectiveStop <> "" Then
                entry.RowForeColor = p.StatusWarning : entry.RowBold = True
            ElseIf idle Then
                entry.RowForeColor = p.TextMuted
            ElseIf w.Alive Then
                entry.RowForeColor = p.StatusSuccess : entry.RowBold = True
            Else
                entry.RowForeColor = p.TextMuted
            End If
            entry.SearchText = $"{w.Slot} {agentModel} {repoText} {ticketText} {titleText} {aliveText}"
            entries.Add(entry)
        Next
        UpdateStopWorkerButton()
        Return entries
    End Function

    Private Function BuildPassEntries(snapshot As DashboardLiveSnapshot, p As ThemePalette) As List(Of DetachedRowEntry)
        Dim entries As New List(Of DetachedRowEntry)()
        If snapshot.Passes Is Nothing Then Return entries

        For Each pass In snapshot.Passes
            If pass Is Nothing Then Continue For
            Dim finTime = pass.FinishedAt
            If finTime.Length >= 16 Then finTime = finTime.Substring(5, 11).Replace("T", " ")
            Dim move = If(pass.StatusBefore = "" AndAlso pass.StatusAfter = "", "", $"{pass.StatusBefore} → {pass.StatusAfter}")
            Dim costText = If(pass.CostUsd.HasValue, $"${pass.CostUsd.Value.ToString("0.00", CultureInfo.InvariantCulture)}", "")
            Dim durationText = Math.Round(pass.Seconds, 1).ToString("0.0", CultureInfo.InvariantCulture)
            Dim exitCodeText = pass.ExitCode.ToString(CultureInfo.InvariantCulture)
            Dim outcomeLabel = PortfolioState.FormatPassOutcomeLabel(pass.Outcome, pass.Moved)
            Dim agentModel = MainForm.FormatAgentModel(pass.Agent, pass.Model)

            Dim entry As New DetachedRowEntry With {
                .RowKey = finTime,
                .SecondaryKey = pass.Id,
                .RepoKey = pass.Repo,
                .TicketId = pass.Id,
                .Tag = pass
            }
            entry.Cells("colTime") = finTime
            entry.SortValues("colTime") = pass.FinishedAt
            entry.Cells("colPassRepo") = pass.Repo
            entry.Cells("colPassTicket") = pass.Id
            entry.Cells("colStatusMove") = move
            entry.Cells("colOutcome") = outcomeLabel
            entry.CellForeColors("colOutcome") = MainForm.PassOutcomeColor(pass.Outcome, pass.Moved, p)
            entry.CellTips("colOutcome") = PortfolioState.FormatPassOutcomeTooltip(pass.Outcome, pass.Moved)
            entry.Cells("colModel") = agentModel
            If pass.Complexity <> "" OrElse pass.CostUsd.HasValue Then
                entry.CellTips("colModel") = $"agent={pass.Agent} model={pass.Model}" &
                    If(pass.Complexity <> "", $" complexity={pass.Complexity}", "") &
                    If(pass.CostUsd.HasValue, $" est=${pass.CostUsd.Value.ToString("0.0000", CultureInfo.InvariantCulture)}", "")
            End If
            entry.Cells("colCost") = costText
            entry.SortValues("colCost") = If(pass.CostUsd.HasValue, pass.CostUsd.Value, -1.0)
            entry.Cells("colDur") = durationText
            entry.SortValues("colDur") = pass.Seconds
            entry.Cells("colExit") = exitCodeText
            entry.SortValues("colExit") = pass.ExitCode

            entry.SearchText = $"{finTime} {pass.Repo} {pass.Id} {move} {outcomeLabel} {pass.Outcome} {agentModel}"
            entries.Add(entry)
        Next
        Return entries
    End Function

    Private Shared Function BuildReleaseMap(releases As ReleasesSnapshot) As Dictionary(Of String, ReleaseRepo)
        If releases Is Nothing OrElse Not releases.Ok Then Return Nothing
        Dim map As New Dictionary(Of String, ReleaseRepo)(StringComparer.Ordinal)
        For Each r In releases.Repos
            If r.Key <> "" AndAlso Not map.ContainsKey(r.Key) Then map(r.Key) = r
        Next
        Return map
    End Function

    Private Function SaveGridState() As GridViewState
        Dim st As New GridViewState With {
            .FirstRow = If(dgvPanel.Rows.Count > 0, dgvPanel.FirstDisplayedScrollingRowIndex, -1),
            .HorizOffset = dgvPanel.HorizontalScrollingOffset,
            .SelectedKey = ""
        }
        If dgvPanel.SelectedRows.Count > 0 Then
            Dim entry = TryCast(dgvPanel.SelectedRows(0).Tag, DetachedRowEntry)
            If entry IsNot Nothing Then
                st.SelectedKey = $"{entry.RowKey}|{entry.SecondaryKey}"
            End If
        End If
        Return st
    End Function

    Private Sub RestoreGridState(state As GridViewState)
        dgvPanel.ClearSelection()
        If Not String.IsNullOrEmpty(state.SelectedKey) Then
            For i = 0 To dgvPanel.Rows.Count - 1
                Dim entry = TryCast(dgvPanel.Rows(i).Tag, DetachedRowEntry)
                If entry IsNot Nothing AndAlso String.Equals($"{entry.RowKey}|{entry.SecondaryKey}", state.SelectedKey, StringComparison.Ordinal) Then
                    dgvPanel.Rows(i).Selected = True
                    Try
                        dgvPanel.CurrentCell = dgvPanel.Rows(i).Cells(0)
                    Catch
                    End Try
                    Exit For
                End If
            Next
        End If
        If state.FirstRow >= 0 AndAlso state.FirstRow < dgvPanel.Rows.Count Then
            Try
                dgvPanel.FirstDisplayedScrollingRowIndex = state.FirstRow
            Catch
            End Try
        End If
        If state.HorizOffset > 0 Then
            Try
                dgvPanel.HorizontalScrollingOffset = state.HorizOffset
            Catch
            End Try
        End If
    End Sub

    Private Function GetRowEntry(rowIndex As Integer) As DetachedRowEntry
        If rowIndex < 0 OrElse rowIndex >= dgvPanel.Rows.Count Then Return Nothing
        Return TryCast(dgvPanel.Rows(rowIndex).Tag, DetachedRowEntry)
    End Function

    Private Sub OnGridCellClick(sender As Object, e As DataGridViewCellEventArgs)
        If e.RowIndex < 0 OrElse e.ColumnIndex < 0 Then Return
        Dim entry = GetRowEntry(e.RowIndex)
        If entry Is Nothing Then Return

        If _surface = DetachedPanelSurface.Projects Then
            Dim r = TryCast(entry.Tag, RepoInfo)
            If r Is Nothing Then Return
            Dim column = dgvPanel.Columns(e.ColumnIndex).Name
            Select Case column
                Case "colQueued"
                    _callbacks.ListRepoQueued?.Invoke(r)
                Case "colAsk", "colTest", "colOutside", "colChain", "colUnbuilt"
                    _callbacks.ListInbox?.Invoke(r, column)
                Case "colActions"
                    Dim rect = dgvPanel.GetCellDisplayRectangle(e.ColumnIndex, e.RowIndex, False)
                    Dim anchor = If(rect.Width > 0 AndAlso rect.Height > 0,
                        dgvPanel.PointToScreen(New Point(rect.Left, rect.Bottom)),
                        Cursor.Position)
                    _callbacks.ShowRepoActionsMenu?.Invoke(r, anchor)
            End Select
        End If
    End Sub

    Private Sub OnGridCellDoubleClick(sender As Object, e As DataGridViewCellEventArgs)
        If e.RowIndex < 0 Then Return
        Dim entry = GetRowEntry(e.RowIndex)
        If entry Is Nothing Then Return

        Select Case _surface
            Case DetachedPanelSurface.Releases
                _callbacks.OpenReleaseNotes?.Invoke(entry.RepoKey)
            Case DetachedPanelSurface.Queue, DetachedPanelSurface.Workers, DetachedPanelSurface.Passes
                _callbacks.OpenTicketSpec?.Invoke(entry.RepoKey, entry.TicketId)
        End Select
    End Sub

    Private Sub OnGridCellMouseUp(sender As Object, e As DataGridViewCellMouseEventArgs)
        If e.Button <> MouseButtons.Right OrElse e.RowIndex < 0 Then Return
        dgvPanel.ClearSelection()
        dgvPanel.Rows(e.RowIndex).Selected = True
        dgvPanel.CurrentCell = dgvPanel.Rows(e.RowIndex).Cells(Math.Max(0, e.ColumnIndex))
        Dim entry = GetRowEntry(e.RowIndex)
        If entry Is Nothing Then Return

        If _surface = DetachedPanelSurface.Projects Then
            Dim r = TryCast(entry.Tag, RepoInfo)
            If r IsNot Nothing Then _callbacks.ShowRepoActionsMenu?.Invoke(r, Cursor.Position)
        ElseIf _surface = DetachedPanelSurface.Workers Then
            Dim w = TryCast(entry.Tag, WorkerInfo)
            If w IsNot Nothing Then _callbacks.ShowWorkerActionsMenu?.Invoke(w, Cursor.Position)
        End If
    End Sub

    Private Sub OnGridSelectionChanged(sender As Object, e As EventArgs)
        If Not _isRendering AndAlso Not _suppressLinkBroadcast Then UpdateStopWorkerButton()
        If _isRendering OrElse _suppressLinkBroadcast OrElse dgvPanel.SelectedRows.Count = 0 Then Return
        Dim entry = TryCast(dgvPanel.SelectedRows(0).Tag, DetachedRowEntry)
        If entry Is Nothing Then Return
        If entry.RepoKey <> "" OrElse entry.TicketId <> "" Then
            _callbacks.NotifySelection?.Invoke(entry.RepoKey, entry.TicketId)
            _callbacks.SelectionBus?.Publish(entry.RepoKey, entry.TicketId, SelectionWindowId)
        End If
    End Sub

    Private Function GetSelectedWorker() As WorkerInfo
        If _surface <> DetachedPanelSurface.Workers OrElse dgvPanel Is Nothing OrElse dgvPanel.SelectedRows.Count = 0 Then Return Nothing
        Dim entry = TryCast(dgvPanel.SelectedRows(0).Tag, DetachedRowEntry)
        If entry Is Nothing Then Return Nothing
        Return TryCast(entry.Tag, WorkerInfo)
    End Function

    Private Sub UpdateStopWorkerButton()
        If _surface <> DetachedPanelSurface.Workers OrElse btnStopWorker Is Nothing OrElse IsDisposed Then Return
        If _stopWorkerBusy Then
            btnStopWorker.Enabled = False
            Return
        End If
        Dim w = GetSelectedWorker()
        If w Is Nothing OrElse Not w.Alive Then
            btnStopWorker.Enabled = False
            btnStopWorker.Text = "⏹ Stop after ticket"
            _tip.SetToolTip(btnStopWorker, "Select an active worker row to let it finish its current ticket and exit without taking another one ('pq stop -Worker <slot> -Level drain')")
            Return
        End If
        Dim stopInfo = If(_lastSnapshot IsNot Nothing, _lastSnapshot.StopInfo, Nothing)
        Dim directStop = PortfolioState.GetDirectWorkerStopLevel(stopInfo, w.Slot)
        btnStopWorker.Enabled = True
        If directStop <> "" Then
            btnStopWorker.Text = $"↩ Cancel #{w.Slot} stop"
            _tip.SetToolTip(btnStopWorker, $"Cancel the pending '{directStop}' stop for worker #{w.Slot} so it keeps taking new tickets ('pq stop -Worker {w.Slot} -Cancel')")
        Else
            btnStopWorker.Text = $"⏹ Stop #{w.Slot} after ticket"
            _tip.SetToolTip(btnStopWorker, $"Let worker #{w.Slot} finish its current ticket (all remaining passes), then exit without taking another ticket ('pq stop -Worker {w.Slot} -Level drain'). Other workers keep running.")
        End If
    End Sub

    Private Async Sub OnStopWorkerClick(sender As Object, e As EventArgs)
        Dim w = GetSelectedWorker()
        If w Is Nothing OrElse Not w.Alive OrElse _callbacks.ToggleWorkerDrainStop Is Nothing OrElse _stopWorkerBusy Then Return
        _stopWorkerBusy = True
        btnStopWorker.Enabled = False
        Try
            Await _callbacks.ToggleWorkerDrainStop(w)
        Finally
            _stopWorkerBusy = False
            If Not IsDisposed Then UpdateStopWorkerButton()
        End Try
    End Sub
End Class
