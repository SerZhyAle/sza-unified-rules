Option Explicit On
Option Strict On

Imports System.Diagnostics
Imports System.Globalization
Imports System.Linq
Imports System.Threading

''' <summary>
''' Queue-first collapsible bottom drawer inside FormProjectWorkspace showing project-scoped
''' active sessions/workers, auto-discovered build/check/run scripts with live ANSI-stripped
''' streaming output and verdict badge, and async read-only git modified file counts (CANONR-0979).
''' </summary>
Public Partial Class FormProjectWorkspace
    Private Const FilterKeyDrawerExpanded As String = "drawerExpanded"
    Private Const FilterKeyDrawerTab As String = "drawerTab"
    Private Const MaxScriptOutputChars As Integer = 400000
    Private Const GitStatusTimeoutMs As Integer = 10000

    Public Enum ProjectDrawerTab
        Sessions = 0
        Scripts = 1
        Changes = 2
    End Enum

    Private _drawerExpanded As Boolean = False
    Private _activeDrawerTab As ProjectDrawerTab = ProjectDrawerTab.Sessions
    Private _savedDrawerSplitterDistance As Integer = 0
    Private _suppressDrawerSplitterEvents As Boolean = False
    Private _expectingWorkspaceSessionLaunch As Boolean = False
    Private _drawerInitialLoaded As Boolean = False

    Private ReadOnly _windowLaunchedSessions As New List(Of SessionRecord)()
    Private _discoveredScripts As New List(Of ProjectScriptEntry)()
    Private _drawerLauncherActions As New Dictionary(Of String, LauncherAction)(StringComparer.OrdinalIgnoreCase)
    Private _lastDrawerRunRecord As LauncherRunRecord = Nothing
    Private _lastDrawerRunLog As String = ""
    Private _isDiscoveringScripts As Boolean = False

    Private _runningScriptProcess As Process = Nothing
    Private _scriptCts As CancellationTokenSource = Nothing
    Private _scriptStopwatch As Stopwatch = Nothing
    Private _isScriptRunning As Boolean = False
    Private _scriptCancelled As Boolean = False
    Private _scriptVerdictKind As String = "idle"
    Private _scriptVerdictText As String = "Idle"

    Private _isLoadingChanges As Boolean = False
    Private _changesListExpanded As Boolean = False
    Private _lastGitChanges As ProjectGitChangesSnapshot = Nothing

    Private _drawerTickTimer As System.Windows.Forms.Timer = Nothing
    Private _drawerMonoFont As Font = Nothing

    ' Drawer toggle and container controls.
    Protected btnToggleDrawer As Button
    Protected pnlDrawerRoot As Panel
    Protected pnlDrawerHeader As TableLayoutPanel
    Protected lblDrawerTitle As Label
    Protected lblDrawerStatus As Label
    Protected btnDrawerClose As Button
    Protected tabDrawer As TabControl
    Protected tabDrawerSessions As TabPage
    Protected tabDrawerScripts As TabPage
    Protected tabDrawerChanges As TabPage

    ' Sessions tab controls.
    Protected pnlDrawerSessionsBar As FlowLayoutPanel
    Protected btnDrawerFollowTranscript As Button
    Protected btnDrawerStopAfterPass As Button
    Protected btnDrawerFocusSession As Button
    Protected btnDrawerLaunchSession As Button
    Protected btnDrawerRefreshSessions As Button
    Protected dgvDrawerSessions As DataGridView
    Protected lblDrawerSessionsEmpty As Label

    ' Scripts tab controls.
    Protected pnlDrawerScriptsBar As FlowLayoutPanel
    Protected cmbDrawerScripts As ComboBox
    Protected btnDrawerRunScript As Button
    Protected btnDrawerCancelScript As Button
    Protected btnDrawerCopyLog As Button
    Protected btnDrawerRediscoverScripts As Button
    Protected btnDrawerOpenLauncher As Button
    Protected btnDrawerCreateBug As Button
    Protected btnDrawerAskAiFix As Button
    Protected lblDrawerScriptElapsed As Label
    Protected lblDrawerScriptVerdict As Label
    Protected lblDrawerScriptStatus As Label
    Protected lblDrawerScriptPreview As Label
    Protected txtDrawerScriptOutput As TextBox

    ' Changes tab controls.
    Protected pnlDrawerChangesBar As FlowLayoutPanel
    Protected lblDrawerChangesSummary As Label
    Protected btnDrawerToggleChangesList As Button
    Protected btnDrawerRefreshChanges As Button
    Protected dgvDrawerChanges As DataGridView

    Public ReadOnly Property IsDrawerExpanded As Boolean
        Get
            Return _drawerExpanded
        End Get
    End Property

    Public ReadOnly Property ActiveDrawerTab As ProjectDrawerTab
        Get
            Return _activeDrawerTab
        End Get
    End Property

    ' ---- UI construction ----

    Private Sub InitializeDrawerUi()
        btnToggleDrawer = New Button With {
            .Name = "btnToggleDrawer",
            .Text = "▸ &Drawer",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(86, 26),
            .Padding = New Padding(6, 0, 6, 0),
            .Margin = New Padding(0, 1, 8, 1),
            .AccessibleName = "Toggle project drawer",
            .AccessibleRole = AccessibleRole.PushButton
        }
        _tip.SetToolTip(btnToggleDrawer, "Toggle project drawer for sessions, scripts, and changes (Ctrl+D)")
        AddHandler btnToggleDrawer.Click, Sub() ToggleDrawerExpanded()

        _drawerSplitter = New SplitContainer With {
            .Name = "splitDrawer",
            .Dock = DockStyle.Fill,
            .Orientation = Orientation.Horizontal,
            .FixedPanel = FixedPanel.Panel2,
            .Panel1MinSize = 120,
            .Panel2MinSize = 140,
            .Panel2Collapsed = True,
            .SplitterWidth = 5
        }
        AddHandler _drawerSplitter.SplitterMoved, AddressOf OnDrawerSplitterMoved

        pnlDrawerRoot = New Panel With {
            .Name = "pnlDrawerRoot",
            .Dock = DockStyle.Fill
        }

        pnlDrawerHeader = New TableLayoutPanel With {
            .Name = "pnlDrawerHeader",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .ColumnCount = 3,
            .RowCount = 1,
            .Padding = New Padding(8, 3, 8, 3),
            .Margin = New Padding(0)
        }
        pnlDrawerHeader.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        pnlDrawerHeader.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlDrawerHeader.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        pnlDrawerHeader.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        lblDrawerTitle = New Label With {
            .Name = "lblDrawerTitle",
            .Text = "Project Drawer",
            .AutoSize = True,
            .UseMnemonic = False,
            .Margin = New Padding(0, 4, 10, 2),
            .AccessibleName = "Project drawer heading"
        }

        lblDrawerStatus = New Label With {
            .Name = "lblDrawerStatus",
            .Text = "",
            .AutoSize = True,
            .UseMnemonic = False,
            .Dock = DockStyle.Fill,
            .Margin = New Padding(0, 4, 8, 2),
            .AccessibleName = "Project drawer summary status"
        }

        btnDrawerClose = New Button With {
            .Name = "btnDrawerClose",
            .Text = "Hide Drawer",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(86, 24),
            .Padding = New Padding(6, 0, 6, 0),
            .Margin = New Padding(0),
            .AccessibleName = "Hide project drawer"
        }
        _tip.SetToolTip(btnDrawerClose, "Collapse the project drawer (Ctrl+D)")
        AddHandler btnDrawerClose.Click, Sub() SetDrawerExpanded(False)

        pnlDrawerHeader.Controls.Add(lblDrawerTitle, 0, 0)
        pnlDrawerHeader.Controls.Add(lblDrawerStatus, 1, 0)
        pnlDrawerHeader.Controls.Add(btnDrawerClose, 2, 0)

        tabDrawer = New TabControl With {
            .Name = "tabDrawer",
            .Dock = DockStyle.Fill
        }
        AddHandler tabDrawer.SelectedIndexChanged, AddressOf OnDrawerTabSelectedIndexChanged

        BuildDrawerSessionsTab()
        BuildDrawerScriptsTab()
        BuildDrawerChangesTab()

        tabDrawer.TabPages.AddRange({tabDrawerSessions, tabDrawerScripts, tabDrawerChanges})

        pnlDrawerRoot.Controls.Add(tabDrawer)
        pnlDrawerRoot.Controls.Add(pnlDrawerHeader)
        _drawerSplitter.Panel2.Controls.Add(pnlDrawerRoot)
    End Sub

    Private Sub BuildDrawerSessionsTab()
        tabDrawerSessions = New TabPage("Sessions") With {
            .Name = "tabDrawerSessions",
            .Padding = New Padding(4)
        }

        pnlDrawerSessionsBar = New FlowLayoutPanel With {
            .Name = "pnlDrawerSessionsBar",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .WrapContents = True,
            .Padding = New Padding(2, 2, 2, 4),
            .Margin = New Padding(0)
        }

        btnDrawerFollowTranscript = CreateDrawerButton("btnDrawerFollowTranscript", "Follow Transcript", "Open a terminal following the selected worker's live transcript ('pq tail -Worker <slot>')")
        btnDrawerFollowTranscript.Enabled = False
        AddHandler btnDrawerFollowTranscript.Click, AddressOf OnDrawerFollowTranscriptClick

        btnDrawerStopAfterPass = CreateDrawerButton("btnDrawerStopAfterPass", "Stop After Pass", "Ask the selected worker to stop after its current pass ('pq stop -Worker <slot>')")
        btnDrawerStopAfterPass.Enabled = False
        AddHandler btnDrawerStopAfterPass.Click, AddressOf OnDrawerStopAfterPassClick

        btnDrawerFocusSession = CreateDrawerButton("btnDrawerFocusSession", "Focus Session", "Bring the selected selective session window to the front")
        btnDrawerFocusSession.Enabled = False
        AddHandler btnDrawerFocusSession.Click, AddressOf OnDrawerFocusSessionClick

        btnDrawerLaunchSession = CreateDrawerButton("btnDrawerLaunchSession", "Launch Session", "Launch a selective session scoped to this project or selected ticket")
        AddHandler btnDrawerLaunchSession.Click, Sub() LaunchSelectiveSessionAction()

        btnDrawerRefreshSessions = CreateDrawerButton("btnDrawerRefreshSessions", "↻ Refresh", "Reload live workers and selective sessions for this project")
        AddHandler btnDrawerRefreshSessions.Click, Sub() RefreshDrawerSessionsAsync()

        pnlDrawerSessionsBar.Controls.AddRange({
            btnDrawerFollowTranscript,
            btnDrawerStopAfterPass,
            btnDrawerFocusSession,
            btnDrawerLaunchSession,
            btnDrawerRefreshSessions
        })

        lblDrawerSessionsEmpty = New Label With {
            .Name = "lblDrawerSessionsEmpty",
            .Text = "No active workers or selective sessions on this project.",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .UseMnemonic = False,
            .Padding = New Padding(4, 3, 4, 3)
        }

        dgvDrawerSessions = New DataGridView With {
            .Name = "dgvDrawerSessions",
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
            .AccessibleName = "Active workers and selective sessions for this project"
        }
        ThemeService.EnableDoubleBuffering(dgvDrawerSessions)
        AddDrawerTextColumn(dgvDrawerSessions, "colDrawerSessSlot", "Slot / Session", 140, 88)
        AddDrawerTextColumn(dgvDrawerSessions, "colDrawerSessTicket", "Ticket", 110, 72)
        AddDrawerTextColumn(dgvDrawerSessions, "colDrawerSessAgent", "Agent / Model", 180, 100)
        AddDrawerTextColumn(dgvDrawerSessions, "colDrawerSessElapsed", "Elapsed", 84, 58)
        AddDrawerTextColumn(dgvDrawerSessions, "colDrawerSessLastSeen", "Last Seen / State", 200, 100)
        Dim lastSeenCol = dgvDrawerSessions.Columns("colDrawerSessLastSeen")
        If lastSeenCol IsNot Nothing Then lastSeenCol.AutoSizeMode = DataGridViewAutoSizeColumnMode.Fill

        AddHandler dgvDrawerSessions.SelectionChanged, Sub() UpdateDrawerSessionButtons()
        AddHandler dgvDrawerSessions.CellDoubleClick, AddressOf OnDrawerSessionsCellDoubleClick

        tabDrawerSessions.Controls.Add(dgvDrawerSessions)
        tabDrawerSessions.Controls.Add(lblDrawerSessionsEmpty)
        tabDrawerSessions.Controls.Add(pnlDrawerSessionsBar)
    End Sub

    Private Sub BuildDrawerScriptsTab()
        tabDrawerScripts = New TabPage("Scripts") With {
            .Name = "tabDrawerScripts",
            .Padding = New Padding(4)
        }

        pnlDrawerScriptsBar = New FlowLayoutPanel With {
            .Name = "pnlDrawerScriptsBar",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .WrapContents = True,
            .Padding = New Padding(2, 2, 2, 3),
            .Margin = New Padding(0)
        }

        cmbDrawerScripts = New ComboBox With {
            .Name = "cmbDrawerScripts",
            .DropDownStyle = ComboBoxStyle.DropDownList,
            .Width = 280,
            .Margin = New Padding(0, 2, 6, 2),
            .AccessibleName = "Project scripts and presets"
        }
        AddHandler cmbDrawerScripts.SelectedIndexChanged, Sub() UpdateSelectedScriptPreview()

        btnDrawerRunScript = CreateDrawerButton("btnDrawerRunScript", "▶ Run", "Run the selected command and stream output here")
        btnDrawerRunScript.Enabled = False
        AddHandler btnDrawerRunScript.Click, AddressOf OnDrawerRunScriptClick

        btnDrawerCancelScript = CreateDrawerButton("btnDrawerCancelScript", "■ Cancel", "Terminate the running script process tree")
        btnDrawerCancelScript.Enabled = False
        AddHandler btnDrawerCancelScript.Click, AddressOf OnDrawerCancelScriptClick

        btnDrawerCopyLog = CreateDrawerButton("btnDrawerCopyLog", "Copy Log", "Copy streamed script output to the clipboard")
        btnDrawerCopyLog.Enabled = False
        AddHandler btnDrawerCopyLog.Click, AddressOf OnDrawerCopyLogClick

        btnDrawerRediscoverScripts = CreateDrawerButton("btnDrawerRediscoverScripts", "↻ Rescan", "Rediscover .sza-profile.json commands, root scripts, tools checks, and custom presets")
        AddHandler btnDrawerRediscoverScripts.Click, Sub() DiscoverScriptsAsync()

        btnDrawerOpenLauncher = CreateDrawerButton("btnDrawerOpenLauncher", "🚀 Open Launcher..", "Open the Build & Run Launcher window pre-scoped to this project")
        AddHandler btnDrawerOpenLauncher.Click, AddressOf OnDrawerOpenLauncherClick

        btnDrawerCreateBug = CreateDrawerButton("btnDrawerCreateBug", "Create Bug from Failure", "Draft a new bug ticket pre-filled with this failed run and attached log")
        btnDrawerCreateBug.Visible = False
        btnDrawerCreateBug.Enabled = False
        AddHandler btnDrawerCreateBug.Click, AddressOf OnDrawerCreateBugClick

        btnDrawerAskAiFix = CreateDrawerButton("btnDrawerAskAiFix", "Ask AI to Fix", "Launch a project AI session pre-filled with this failed command and log tail")
        btnDrawerAskAiFix.Visible = False
        btnDrawerAskAiFix.Enabled = False
        AddHandler btnDrawerAskAiFix.Click, AddressOf OnDrawerAskAiFixClick

        lblDrawerScriptElapsed = CreateBadgeLabel("lblDrawerScriptElapsed", "00:00")
        lblDrawerScriptVerdict = CreateBadgeLabel("lblDrawerScriptVerdict", "Idle")

        lblDrawerScriptStatus = New Label With {
            .Name = "lblDrawerScriptStatus",
            .Text = "",
            .AutoSize = True,
            .UseMnemonic = False,
            .Margin = New Padding(4, 5, 2, 2),
            .AccessibleName = "Script action status"
        }

        pnlDrawerScriptsBar.Controls.AddRange({
            cmbDrawerScripts, btnDrawerRunScript, btnDrawerCancelScript, btnDrawerCopyLog,
            btnDrawerRediscoverScripts, btnDrawerOpenLauncher, btnDrawerCreateBug, btnDrawerAskAiFix,
            lblDrawerScriptElapsed, lblDrawerScriptVerdict, lblDrawerScriptStatus
        })

        lblDrawerScriptPreview = New Label With {
            .Name = "lblDrawerScriptPreview",
            .Text = "Select a discovered script or custom preset to preview its command.",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .UseMnemonic = False,
            .Padding = New Padding(4, 1, 4, 3),
            .AccessibleName = "Selected script command preview"
        }

        txtDrawerScriptOutput = New TextBox With {
            .Name = "txtDrawerScriptOutput",
            .Dock = DockStyle.Fill,
            .Multiline = True,
            .ReadOnly = True,
            .ScrollBars = ScrollBars.Both,
            .WordWrap = False,
            .BorderStyle = BorderStyle.FixedSingle,
            .AccessibleName = "Live script output"
        }

        tabDrawerScripts.Controls.Add(txtDrawerScriptOutput)
        tabDrawerScripts.Controls.Add(lblDrawerScriptPreview)
        tabDrawerScripts.Controls.Add(pnlDrawerScriptsBar)
    End Sub

    Private Sub BuildDrawerChangesTab()
        tabDrawerChanges = New TabPage("Changes") With {
            .Name = "tabDrawerChanges",
            .Padding = New Padding(4)
        }

        pnlDrawerChangesBar = New FlowLayoutPanel With {
            .Name = "pnlDrawerChangesBar",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .WrapContents = True,
            .Padding = New Padding(2, 2, 2, 4),
            .Margin = New Padding(0)
        }

        lblDrawerChangesSummary = CreateBadgeLabel("lblDrawerChangesSummary", "Not checked yet")

        btnDrawerToggleChangesList = CreateDrawerButton("btnDrawerToggleChangesList", "▸ Show files", "Expand or collapse the modified file list")
        btnDrawerToggleChangesList.Enabled = False
        AddHandler btnDrawerToggleChangesList.Click, AddressOf OnDrawerToggleChangesListClick

        btnDrawerRefreshChanges = CreateDrawerButton("btnDrawerRefreshChanges", "↻ Refresh", "Run read-only git status --porcelain off the UI thread")
        AddHandler btnDrawerRefreshChanges.Click, Sub() RefreshGitChangesAsync()

        pnlDrawerChangesBar.Controls.AddRange({
            lblDrawerChangesSummary,
            btnDrawerToggleChangesList,
            btnDrawerRefreshChanges
        })

        dgvDrawerChanges = New DataGridView With {
            .Name = "dgvDrawerChanges",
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
            .Visible = False,
            .AccessibleName = "Modified git files"
        }
        ThemeService.EnableDoubleBuffering(dgvDrawerChanges)
        AddDrawerTextColumn(dgvDrawerChanges, "colChangeStatus", "Status", 96, 68)
        AddDrawerTextColumn(dgvDrawerChanges, "colChangeCode", "Code", 52, 40)
        AddDrawerTextColumn(dgvDrawerChanges, "colChangePath", "Path", 360, 140)
        Dim pathCol = dgvDrawerChanges.Columns("colChangePath")
        If pathCol IsNot Nothing Then pathCol.AutoSizeMode = DataGridViewAutoSizeColumnMode.Fill

        tabDrawerChanges.Controls.Add(dgvDrawerChanges)
        tabDrawerChanges.Controls.Add(pnlDrawerChangesBar)
    End Sub

    Private Function CreateDrawerButton(name As String, text As String, tooltip As String) As Button
        Dim btn As New Button With {
            .Name = name,
            .Text = text,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(64, 24),
            .Padding = New Padding(6, 0, 6, 0),
            .Margin = New Padding(0, 1, 5, 1),
            .AccessibleName = text.Replace("&", "").Trim(),
            .AccessibleRole = AccessibleRole.PushButton
        }
        _tip.SetToolTip(btn, tooltip)
        Return btn
    End Function

    Private Shared Sub AddDrawerTextColumn(grid As DataGridView, name As String, header As String, width As Integer, minWidth As Integer)
        grid.Columns.Add(name, header)
        Dim col = grid.Columns(name)
        col.Width = grid.LogicalToDeviceUnits(width)
        col.MinimumWidth = grid.LogicalToDeviceUnits(minWidth)
        col.SortMode = DataGridViewColumnSortMode.NotSortable
    End Sub

    ' ---- Lifecycle & persistence ----

    Private Sub InitializeDrawerFonts()
        If _badgeFont IsNot Nothing AndAlso lblDrawerTitle IsNot Nothing Then
            lblDrawerTitle.Font = _badgeFont
        End If
        If _badgeFont IsNot Nothing AndAlso lblDrawerScriptVerdict IsNot Nothing Then
            lblDrawerScriptVerdict.Font = _badgeFont
        End If
        _drawerMonoFont = New Font("Consolas", 8.75F, FontStyle.Regular)
        If txtDrawerScriptOutput IsNot Nothing Then
            txtDrawerScriptOutput.Font = _drawerMonoFont
        End If
    End Sub

    Private Sub InitializeDrawerLifecycle()
        _drawerTickTimer = New System.Windows.Forms.Timer With {
            .Interval = 1000
        }
        AddHandler _drawerTickTimer.Tick, AddressOf OnDrawerTick

        AddHandler SessionRegistry.DefaultInstance.SessionsChanged, AddressOf OnGlobalSessionsChanged
        AddHandler SessionLauncher.SessionLaunched, AddressOf OnSessionLaunchedByLauncher

        SetDrawerTabSelection(_activeDrawerTab)
        ApplyDrawerExpandedVisuals(applySplitterNow:=False)
        RenderDrawerSessions()
    End Sub

    Private Sub OnDrawerShown()
        If IsDisposed Then Return
        If _drawerExpanded Then
            ApplyDrawerSplitterDistance()
            EnsureDrawerInitialDataLoaded()
            EnsureDrawerTimerState()
        End If
    End Sub

    Private Sub DisposeDrawerResources()
        RemoveHandler SessionRegistry.DefaultInstance.SessionsChanged, AddressOf OnGlobalSessionsChanged
        RemoveHandler SessionLauncher.SessionLaunched, AddressOf OnSessionLaunchedByLauncher

        If _drawerTickTimer IsNot Nothing Then
            _drawerTickTimer.Stop()
            _drawerTickTimer.Dispose()
            _drawerTickTimer = Nothing
        End If

        StopRunningScriptProcess()

        If _drawerMonoFont IsNot Nothing Then
            _drawerMonoFont.Dispose()
            _drawerMonoFont = Nothing
        End If
    End Sub

    Private Sub RestoreDrawerStateFromPersisted(layout As WindowLayoutData)
        Dim expandedRaw = ""
        If _persistedFilters.TryGetValue(FilterKeyDrawerExpanded, expandedRaw) Then
            _drawerExpanded = (expandedRaw = "1" OrElse String.Equals(expandedRaw, "true", StringComparison.OrdinalIgnoreCase))
        Else
            _drawerExpanded = False
        End If

        Dim tabRaw = ""
        If _persistedFilters.TryGetValue(FilterKeyDrawerTab, tabRaw) Then
            _activeDrawerTab = ParseDrawerTabKey(tabRaw)
        Else
            _activeDrawerTab = ProjectDrawerTab.Sessions
        End If

        If layout IsNot Nothing AndAlso layout.SplitterDistances IsNot Nothing Then
            Dim savedDist As Integer = 0
            If layout.SplitterDistances.TryGetValue(DrawerSplitterKey, savedDist) AndAlso savedDist > 0 Then
                _savedDrawerSplitterDistance = savedDist
            End If
        End If
    End Sub

    Private Sub SaveDrawerStateToPersisted(layout As WindowLayoutData)
        _persistedFilters(FilterKeyDrawerExpanded) = If(_drawerExpanded, "1", "0")
        _persistedFilters(FilterKeyDrawerTab) = FormatDrawerTabKey(_activeDrawerTab)

        If layout IsNot Nothing AndAlso _savedDrawerSplitterDistance > 0 Then
            If layout.SplitterDistances Is Nothing Then
                layout.SplitterDistances = New Dictionary(Of String, Integer)(StringComparer.Ordinal)
            End If
            layout.SplitterDistances(DrawerSplitterKey) = _savedDrawerSplitterDistance
        End If
    End Sub

    Private Shared Function ParseDrawerTabKey(raw As String) As ProjectDrawerTab
        Select Case If(raw, "").Trim().ToLowerInvariant()
            Case "scripts"
                Return ProjectDrawerTab.Scripts
            Case "changes"
                Return ProjectDrawerTab.Changes
            Case Else
                Return ProjectDrawerTab.Sessions
        End Select
    End Function

    Private Shared Function FormatDrawerTabKey(tab As ProjectDrawerTab) As String
        Select Case tab
            Case ProjectDrawerTab.Scripts
                Return "scripts"
            Case ProjectDrawerTab.Changes
                Return "changes"
            Case Else
                Return "sessions"
        End Select
    End Function

    ' ---- Drawer expand / collapse & tabs ----

    Public Sub ToggleDrawerExpanded()
        SetDrawerExpanded(Not _drawerExpanded)
    End Sub

    Public Sub SetDrawerExpanded(expanded As Boolean, Optional applySplitterNow As Boolean = True)
        If IsDisposed Then Return
        _drawerExpanded = expanded
        _persistedFilters(FilterKeyDrawerExpanded) = If(_drawerExpanded, "1", "0")
        ApplyDrawerExpandedVisuals(applySplitterNow)

        If _drawerExpanded Then
            EnsureDrawerInitialDataLoaded()
            RenderDrawerSessions()
        End If
        EnsureDrawerTimerState()
    End Sub

    Public Sub ShowDrawerTab(tab As ProjectDrawerTab, Optional expandIfCollapsed As Boolean = True)
        If IsDisposed Then Return
        _activeDrawerTab = tab
        _persistedFilters(FilterKeyDrawerTab) = FormatDrawerTabKey(tab)
        SetDrawerTabSelection(tab)
        If expandIfCollapsed AndAlso Not _drawerExpanded Then
            SetDrawerExpanded(True)
        End If
    End Sub

    Private Sub ApplyDrawerExpandedVisuals(applySplitterNow As Boolean)
        If _drawerSplitter IsNot Nothing Then
            _suppressDrawerSplitterEvents = True
            Try
                _drawerSplitter.Panel2Collapsed = Not _drawerExpanded
            Finally
                _suppressDrawerSplitterEvents = False
            End Try
            If _drawerExpanded AndAlso applySplitterNow Then
                ApplyDrawerSplitterDistance()
            End If
        End If
        If btnToggleDrawer IsNot Nothing Then
            btnToggleDrawer.Text = If(_drawerExpanded, "▾ &Drawer", "▸ &Drawer")
        End If
        UpdateDrawerHeaderStatus()
    End Sub

    Private Sub ApplyDrawerSplitterDistance()
        If _drawerSplitter Is Nothing OrElse _drawerSplitter.Panel2Collapsed Then Return
        Dim total = _drawerSplitter.Height
        If total <= 0 Then Return

        Dim minDist = Math.Max(0, _drawerSplitter.Panel1MinSize)
        Dim maxDist = total - _drawerSplitter.SplitterWidth - Math.Max(0, _drawerSplitter.Panel2MinSize)
        If maxDist < minDist Then Return

        Dim target = If(_savedDrawerSplitterDistance > 0, _savedDrawerSplitterDistance, CInt(Math.Round(total * 0.58)))
        Dim clamped = Math.Max(minDist, Math.Min(maxDist, target))
        _suppressDrawerSplitterEvents = True
        Try
            _drawerSplitter.SplitterDistance = clamped
            _savedDrawerSplitterDistance = clamped
        Catch
        Finally
            _suppressDrawerSplitterEvents = False
        End Try
    End Sub

    Private Sub OnDrawerSplitterMoved(sender As Object, e As SplitterEventArgs)
        If _suppressDrawerSplitterEvents OrElse Not _drawerExpanded OrElse _drawerSplitter Is Nothing Then Return
        If _drawerSplitter.SplitterDistance > 0 Then
            _savedDrawerSplitterDistance = _drawerSplitter.SplitterDistance
        End If
    End Sub

    Private Sub SetDrawerTabSelection(tab As ProjectDrawerTab)
        If tabDrawer Is Nothing Then Return
        Dim targetIdx = Math.Max(0, Math.Min(tabDrawer.TabPages.Count - 1, CInt(tab)))
        If tabDrawer.SelectedIndex <> targetIdx Then
            tabDrawer.SelectedIndex = targetIdx
        End If
    End Sub

    Private Sub OnDrawerTabSelectedIndexChanged(sender As Object, e As EventArgs)
        If tabDrawer Is Nothing OrElse tabDrawer.SelectedIndex < 0 Then Return
        _activeDrawerTab = CType(tabDrawer.SelectedIndex, ProjectDrawerTab)
        _persistedFilters(FilterKeyDrawerTab) = FormatDrawerTabKey(_activeDrawerTab)
    End Sub

    Private Sub EnsureDrawerInitialDataLoaded()
        If _drawerInitialLoaded Then Return
        _drawerInitialLoaded = True
        DiscoverScriptsAsync()
        RefreshGitChangesAsync()
    End Sub

    Private Sub EnsureDrawerTimerState()
        If _drawerTickTimer Is Nothing Then Return
        Dim needTick = _drawerExpanded OrElse _isScriptRunning
        If needTick AndAlso Not _drawerTickTimer.Enabled Then
            _drawerTickTimer.Start()
        ElseIf Not needTick AndAlso _drawerTickTimer.Enabled Then
            _drawerTickTimer.Stop()
        End If
    End Sub

    Private Sub OnDrawerTick(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        If _isScriptRunning AndAlso _scriptStopwatch IsNot Nothing AndAlso lblDrawerScriptElapsed IsNot Nothing Then
            Dim nextElapsed = FormatScriptElapsed(_scriptStopwatch.Elapsed)
            If Not String.Equals(lblDrawerScriptElapsed.Text, nextElapsed, StringComparison.Ordinal) Then lblDrawerScriptElapsed.Text = nextElapsed
        End If
        If Not (_drawerExpanded AndAlso _activeDrawerTab = ProjectDrawerTab.Sessions AndAlso dgvDrawerSessions IsNot Nothing) Then Return
        Dim nowUtc = DateTime.UtcNow
        For Each row As DataGridViewRow In dgvDrawerSessions.Rows
            Dim entry = TryCast(row.Tag, ProjectDrawerSessionEntry)
            If entry Is Nothing Then Continue For
            Dim elapsedText = entry.ElapsedText
            If entry.Session IsNot Nothing AndAlso entry.Session.IsActive Then
                elapsedText = SessionRegistry.FormatElapsed(entry.Session.GetElapsed(nowUtc))
            ElseIf entry.Worker IsNot Nothing AndAlso entry.Worker.Alive Then
                Dim sinceDt As DateTimeOffset
                If DateTimeOffset.TryParse(entry.Worker.Since, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, sinceDt) Then
                    Dim el = DateTimeOffset.UtcNow - sinceDt
                    If el.Ticks >= 0 Then elapsedText = $"{Math.Floor(el.TotalMinutes):00}m {el.Seconds:00}s"
                End If
            End If
            If row.Cells(3) IsNot Nothing AndAlso Not Object.Equals(row.Cells(3).Value, elapsedText) Then row.Cells(3).Value = elapsedText
        Next
    End Sub

    Private Sub OnDrawerHooksChanged()
        If IsDisposed Then Return
        RenderDrawerSessions()
        If _drawerInitialLoaded OrElse _drawerExpanded Then
            DiscoverScriptsAsync()
        End If
    End Sub

    Private Sub UpdateDrawerHeaderStatus()
        If lblDrawerStatus Is Nothing Then Return
        Dim sessionCount = If(dgvDrawerSessions IsNot Nothing, dgvDrawerSessions.Rows.Count, 0)
        Dim scriptState = If(_isScriptRunning, "script running", _scriptVerdictText)
        Dim changesText = If(_lastGitChanges IsNot Nothing, _lastGitChanges.SummaryText, "changes unchecked")
        lblDrawerStatus.Text = $"{sessionCount.ToString(CultureInfo.InvariantCulture)} session(s)  |  Scripts: {scriptState}  |  {changesText}"
        lblDrawerStatus.ForeColor = ThemeService.Palette.TextMuted
    End Sub

    ' ---- Sessions section ----

    Private Sub OnGlobalSessionsChanged(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        If InvokeRequired Then
            Try
                BeginInvoke(New Action(Sub()
                                           If Not IsDisposed Then RenderDrawerSessions()
                                       End Sub))
            Catch
            End Try
            Return
        End If
        RenderDrawerSessions()
    End Sub

    Private Sub OnSessionLaunchedByLauncher(sender As Object, e As SessionLauncherResult)
        If IsDisposed OrElse e Is Nothing OrElse Not e.Launched OrElse e.Record Is Nothing Then Return
        If Not String.Equals(If(e.Record.RepoKey, "").Trim(), _repoKey, StringComparison.OrdinalIgnoreCase) Then Return

        Dim shouldExpand = _expectingWorkspaceSessionLaunch
        Dim action As Action = Sub()
                                   If IsDisposed Then Return
                                   TrackWindowLaunchedSession(e.Record)
                                   RenderDrawerSessions()
                                   If shouldExpand Then
                                       ShowDrawerTab(ProjectDrawerTab.Sessions, expandIfCollapsed:=True)
                                   End If
                               End Sub
        If InvokeRequired Then
            Try
                BeginInvoke(action)
            Catch
            End Try
        Else
            action()
        End If
    End Sub

    Private Sub OnFallbackSelectiveSessionLaunched(ticket As ProjectTicketRow, prompt As String)
        If IsDisposed Then Return
        Dim nowIso = DateTime.UtcNow.ToString("O", CultureInfo.InvariantCulture)
        Dim rec As New SessionRecord With {
            .SessionId = "local-" & Guid.NewGuid().ToString("N").Substring(0, 8),
            .Scope = If(ticket IsNot Nothing, SessionScopeKind.Ticket, SessionScopeKind.Project),
            .Runtime = SessionRuntimeKind.Claude,
            .State = SessionState.Running,
            .RepoKey = _repoKey,
            .RepoPath = If(_repo IsNot Nothing, _repo.Path, ""),
            .TicketId = If(ticket IsNot Nothing, ticket.Id, ""),
            .TicketTitle = If(ticket IsNot Nothing, ticket.Title, ""),
            .PromptSummary = SessionRegistry.SummarizePrompt(prompt),
            .LastPrompt = If(prompt, ""),
            .StartedAtUtc = nowIso,
            .LastActivityAtUtc = nowIso,
            .StatusDetail = "External terminal launched"
        }
        TrackWindowLaunchedSession(rec)
        ShowDrawerTab(ProjectDrawerTab.Sessions, expandIfCollapsed:=True)
        RenderDrawerSessions()
    End Sub

    Private Sub TrackWindowLaunchedSession(record As SessionRecord)
        If record Is Nothing OrElse String.IsNullOrWhiteSpace(record.SessionId) Then Return
        SyncLock _windowLaunchedSessions
            _windowLaunchedSessions.RemoveAll(Function(s) s IsNot Nothing AndAlso String.Equals(s.SessionId, record.SessionId, StringComparison.OrdinalIgnoreCase))
            _windowLaunchedSessions.Add(record.Clone())
        End SyncLock
    End Sub

    Private Sub RefreshDrawerSessionsFromContext()
        If IsDisposed Then Return
        RenderDrawerSessions()
    End Sub

    Private Async Sub RefreshDrawerSessionsAsync()
        If IsDisposed Then Return
        Try
            Dim freshWorkers = Await Task.Run(Function() PortfolioState.GetActiveWorkers())
            If IsDisposed Then Return
            If freshWorkers IsNot Nothing Then
                _workers = freshWorkers
            End If
            RenderDrawerSessions()
        Catch ex As Exception
            If IsDisposed Then Return
            _callbacks.LogMessage?.Invoke($"[{_repoKey}] Could not refresh drawer sessions: {ex.Message}")
        End Try
    End Sub

    Private Sub RenderDrawerSessions()
        If dgvDrawerSessions Is Nothing OrElse IsDisposed Then Return

        Dim combinedSessions As New List(Of SessionRecord)()
        Dim registrySessions = SessionRegistry.DefaultInstance.GetActiveSessions()
        If registrySessions IsNot Nothing Then combinedSessions.AddRange(registrySessions)

        If ProjectWorkspaceHooks.ProjectSessionsProvider IsNot Nothing Then
            Try
                Dim hooked = ProjectWorkspaceHooks.ProjectSessionsProvider(_repoKey)
                If hooked IsNot Nothing Then combinedSessions.AddRange(hooked)
            Catch
            End Try
        End If

        SyncLock _windowLaunchedSessions
            combinedSessions.AddRange(_windowLaunchedSessions.Select(Function(s) s.Clone()))
        End SyncLock

        Dim entries = ProjectWorkspaceState.BuildProjectDrawerSessions(_repoKey, _workers, combinedSessions, DateTime.UtcNow)
        Dim sameKeys = (dgvDrawerSessions.Rows.Count = entries.Count)
        If sameKeys Then
            For i = 0 To entries.Count - 1
                Dim existing = TryCast(dgvDrawerSessions.Rows(i).Tag, ProjectDrawerSessionEntry)
                If existing Is Nothing OrElse Not String.Equals(existing.Kind & "|" & existing.DisplaySlotOrId, entries(i).Kind & "|" & entries(i).DisplaySlotOrId, StringComparison.OrdinalIgnoreCase) Then
                    sameKeys = False : Exit For
                End If
            Next
        End If
        If sameKeys Then
            For i = 0 To entries.Count - 1
                Dim entry = entries(i), row = dgvDrawerSessions.Rows(i) : row.Tag = entry
                Dim vals As Object() = {entry.DisplaySlotOrId, entry.TicketId, entry.AgentModel, entry.ElapsedText, entry.LastSeenOrStateText}
                For c = 0 To vals.Length - 1
                    If Not Object.Equals(row.Cells(c).Value, vals(c)) Then row.Cells(c).Value = vals(c)
                Next
                Dim desiredFore = If(Not entry.IsAliveOrActive, ThemeService.Palette.TextMuted, Color.Empty)
                If row.DefaultCellStyle.ForeColor <> desiredFore Then row.DefaultCellStyle.ForeColor = desiredFore
            Next
        Else
            Dim prev = GetSelectedDrawerSessionEntry()
            Dim selectedKey = If(prev IsNot Nothing, prev.Kind & "|" & prev.DisplaySlotOrId, "")
            ThemeService.BeginControlUpdate(dgvDrawerSessions) : dgvDrawerSessions.SuspendLayout()
            Try
                dgvDrawerSessions.Rows.Clear()
                For Each entry In entries
                    Dim row = dgvDrawerSessions.Rows(dgvDrawerSessions.Rows.Add(entry.DisplaySlotOrId, entry.TicketId, entry.AgentModel, entry.ElapsedText, entry.LastSeenOrStateText))
                    row.Tag = entry
                    If Not entry.IsAliveOrActive Then row.DefaultCellStyle.ForeColor = ThemeService.Palette.TextMuted
                    If selectedKey.Length > 0 AndAlso String.Equals(entry.Kind & "|" & entry.DisplaySlotOrId, selectedKey, StringComparison.OrdinalIgnoreCase) Then row.Selected = True
                Next
            Finally
                dgvDrawerSessions.ResumeLayout(True) : ThemeService.EndControlUpdate(dgvDrawerSessions)
            End Try
        End If
        If lblDrawerSessionsEmpty IsNot Nothing AndAlso lblDrawerSessionsEmpty.Visible <> (entries.Count = 0) Then lblDrawerSessionsEmpty.Visible = (entries.Count = 0)
        If tabDrawerSessions IsNot Nothing Then
            Dim nextTabText = If(entries.Count > 0, $"Sessions ({entries.Count.ToString(CultureInfo.InvariantCulture)})", "Sessions")
            If Not String.Equals(tabDrawerSessions.Text, nextTabText, StringComparison.Ordinal) Then tabDrawerSessions.Text = nextTabText
        End If
        UpdateDrawerSessionButtons() : UpdateDrawerHeaderStatus()
    End Sub

    Private Function GetSelectedDrawerSessionEntry() As ProjectDrawerSessionEntry
        If dgvDrawerSessions Is Nothing OrElse dgvDrawerSessions.SelectedRows.Count = 0 Then Return Nothing
        Return TryCast(dgvDrawerSessions.SelectedRows(0).Tag, ProjectDrawerSessionEntry)
    End Function

    Private Sub UpdateDrawerSessionButtons()
        Dim entry = GetSelectedDrawerSessionEntry()
        Dim isAliveWorker = (entry IsNot Nothing AndAlso entry.Worker IsNot Nothing AndAlso entry.Worker.Alive)
        Dim isFocusableSession = (entry IsNot Nothing AndAlso entry.Session IsNot Nothing AndAlso entry.Session.IsActive)
        If btnDrawerFollowTranscript IsNot Nothing Then btnDrawerFollowTranscript.Enabled = isAliveWorker
        If btnDrawerStopAfterPass IsNot Nothing Then btnDrawerStopAfterPass.Enabled = isAliveWorker
        If btnDrawerFocusSession IsNot Nothing Then btnDrawerFocusSession.Enabled = isFocusableSession
    End Sub

    Private Sub OnDrawerSessionsCellDoubleClick(sender As Object, e As DataGridViewCellEventArgs)
        If e.RowIndex < 0 OrElse e.RowIndex >= dgvDrawerSessions.Rows.Count Then Return
        Dim entry = TryCast(dgvDrawerSessions.Rows(e.RowIndex).Tag, ProjectDrawerSessionEntry)
        If entry Is Nothing Then Return
        If entry.Worker IsNot Nothing AndAlso entry.Worker.Alive Then
            OnDrawerFollowTranscriptClick(sender, EventArgs.Empty)
        ElseIf entry.Session IsNot Nothing Then
            OnDrawerFocusSessionClick(sender, EventArgs.Empty)
        End If
    End Sub

    Private Sub OnDrawerFollowTranscriptClick(sender As Object, e As EventArgs)
        Dim entry = GetSelectedDrawerSessionEntry()
        If entry Is Nothing OrElse entry.Worker Is Nothing OrElse Not entry.Worker.Alive Then Return
        Dim slot = entry.Worker.Slot.ToString(CultureInfo.InvariantCulture)
        Dim err = PqCli.LaunchInteractive("tail", "-Worker", slot)
        If err IsNot Nothing Then
            ShowNoticeBanner($"Could not follow worker #{slot} transcript: {err}", isWarning:=True)
            _callbacks.LogMessage?.Invoke($"[{_repoKey}] pq tail -Worker {slot} failed: {err}")
        Else
            _callbacks.LogMessage?.Invoke($"[{_repoKey}] Following live transcript of worker #{slot}.")
        End If
    End Sub

    Private Async Sub OnDrawerStopAfterPassClick(sender As Object, e As EventArgs)
        Dim entry = GetSelectedDrawerSessionEntry()
        If entry Is Nothing OrElse entry.Worker Is Nothing OrElse Not entry.Worker.Alive Then Return
        Dim slot = entry.Worker.Slot.ToString(CultureInfo.InvariantCulture)
        If btnDrawerStopAfterPass IsNot Nothing Then btnDrawerStopAfterPass.Enabled = False
        Try
            Dim res = Await PqCli.RunSilentAsync("stop", "-Worker", slot)
            If IsDisposed Then Return
            If res.Success Then
                ShowNoticeBanner($"Requested stop after current pass for worker #{slot}.", isWarning:=False)
                NotifyGlobalPortfolioSync($"[{_repoKey}] Stop requested after pass for worker #{slot}.")
                RefreshDrawerSessionsAsync()
            Else
                Dim err = If(Not String.IsNullOrWhiteSpace(res.Message), res.Message, $"exit {res.ExitCode.ToString(CultureInfo.InvariantCulture)}")
                ShowNoticeBanner($"Could not stop worker #{slot}: {err}", isWarning:=True)
                _callbacks.LogMessage?.Invoke($"[{_repoKey}] pq stop -Worker {slot} failed: {err}")
            End If
        Catch ex As Exception
            If IsDisposed Then Return
            ShowNoticeBanner($"Could not stop worker #{slot}: {ex.Message}", isWarning:=True)
            _callbacks.LogMessage?.Invoke($"[{_repoKey}] pq stop -Worker {slot} failed: {ex.Message}")
        Finally
            If Not IsDisposed Then UpdateDrawerSessionButtons()
        End Try
    End Sub

    Private Sub OnDrawerFocusSessionClick(sender As Object, e As EventArgs)
        Dim entry = GetSelectedDrawerSessionEntry()
        If entry Is Nothing OrElse entry.Session Is Nothing Then Return
        Dim focused = SessionRegistry.DefaultInstance.FocusSession(entry.Session)
        If Not focused Then
            _callbacks.LogMessage?.Invoke($"[{_repoKey}] Session '{entry.Session.SessionId}' window could not be focused.")
        End If
    End Sub

    ' ---- Scripts section ----

    Private Async Sub DiscoverScriptsAsync()
        If IsDisposed OrElse _isDiscoveringScripts OrElse _repo Is Nothing Then Return
        _isDiscoveringScripts = True
        Dim repoKeyArg = _repoKey
        Dim repoPathArg = _repo.Path
        Try
            Dim found = Await Task.Run(Function() BuildGroupedDrawerScripts(repoKeyArg, repoPathArg))
            If IsDisposed Then Return
            _discoveredScripts = found.Entries
            _drawerLauncherActions = found.Actions
            PopulateScriptsCombo()
        Catch ex As Exception
            If IsDisposed Then Return
            _callbacks.LogMessage?.Invoke($"[{_repoKey}] Script discovery failed: {ex.Message}")
        Finally
            _isDiscoveringScripts = False
        End Try
    End Sub

    Private Shared Function BuildGroupedDrawerScripts(repoKey As String, repoPath As String) As (Entries As List(Of ProjectScriptEntry), Actions As Dictionary(Of String, LauncherAction))
        Dim entries As New List(Of ProjectScriptEntry)()
        Dim actions As New Dictionary(Of String, LauncherAction)(StringComparer.OrdinalIgnoreCase)
        Dim seenCmds As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
        Dim appendAction = Sub(act As LauncherAction, groupLabel As String, isPreset As Boolean)
                               If act Is Nothing OrElse String.IsNullOrWhiteSpace(act.CommandLine) Then Return
                               If Not seenCmds.Add(act.CommandLine.Trim()) Then Return
                               Dim item As New ProjectScriptEntry With {
                                   .Id = act.Id, .Name = act.Name, .CommandLine = act.CommandLine,
                                   .WorkingDirectory = act.WorkingDirectory, .SourceKind = groupLabel,
                                   .ScriptFilePath = act.ScriptFilePath, .IsDestructive = act.RequireConfirmation,
                                   .DestructiveReason = act.ConfirmationReason, .IsCustomPreset = isPreset
                               }
                               entries.Add(item)
                               If Not String.IsNullOrWhiteSpace(item.Id) Then actions(item.Id) = act
                           End Sub
        Dim grouped = LauncherDiscoveryService.DiscoverGrouped(repoKey, repoPath, includeCustomPresets:=False)
        For Each cat In LauncherCategoryMetadata.GetOrderedCategories()
            Dim bucket As List(Of LauncherAction) = Nothing
            If grouped IsNot Nothing AndAlso grouped.TryGetValue(cat, bucket) AndAlso bucket IsNot Nothing Then
                Dim catLabel = LauncherCategoryMetadata.GetDisplayName(cat)
                For Each act In bucket : appendAction(act, catLabel, False) : Next
            End If
        Next
        For Each preset In LauncherPresetStore.GetPresets(repoKey)
            If preset IsNot Nothing Then appendAction(preset.ToLauncherAction(repoKey, repoPath), "Custom Presets", True)
        Next
        For Each legacy In ProjectWorkspaceState.DiscoverProjectScripts(repoKey, repoPath)
            If legacy IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(legacy.CommandLine) AndAlso seenCmds.Add(legacy.CommandLine.Trim()) Then
                entries.Add(legacy)
            End If
        Next
        Return (entries, actions)
    End Function

    Private Sub PopulateScriptsCombo()
        If cmbDrawerScripts Is Nothing Then Return
        Dim prevId = ""
        Dim prevSel = TryCast(cmbDrawerScripts.SelectedItem, ProjectScriptEntry)
        If prevSel IsNot Nothing Then prevId = prevSel.Id

        cmbDrawerScripts.BeginUpdate()
        Try
            cmbDrawerScripts.Items.Clear()
            Dim restoreIdx = -1
            For i = 0 To _discoveredScripts.Count - 1
                Dim item = _discoveredScripts(i)
                cmbDrawerScripts.Items.Add(item)
                If prevId.Length > 0 AndAlso String.Equals(item.Id, prevId, StringComparison.OrdinalIgnoreCase) Then
                    restoreIdx = i
                End If
            Next
            If cmbDrawerScripts.Items.Count > 0 Then
                cmbDrawerScripts.SelectedIndex = If(restoreIdx >= 0, restoreIdx, 0)
            End If
        Finally
            cmbDrawerScripts.EndUpdate()
        End Try

        If tabDrawerScripts IsNot Nothing Then
            tabDrawerScripts.Text = If(_discoveredScripts.Count > 0, $"Scripts ({_discoveredScripts.Count.ToString(CultureInfo.InvariantCulture)})", "Scripts")
        End If
        UpdateSelectedScriptPreview()
    End Sub

    Private Sub UpdateSelectedScriptPreview()
        Dim selected = TryCast(cmbDrawerScripts?.SelectedItem, ProjectScriptEntry)
        If lblDrawerScriptPreview IsNot Nothing Then
            If selected Is Nothing Then
                lblDrawerScriptPreview.Text = "No runnable scripts discovered in this project."
            ElseIf selected.IsDestructive Then
                lblDrawerScriptPreview.Text = $"⚠ {selected.CommandLine}  ({selected.DestructiveReason})"
            Else
                lblDrawerScriptPreview.Text = selected.CommandLine
            End If
        End If
        If btnDrawerRunScript IsNot Nothing Then
            btnDrawerRunScript.Enabled = (selected IsNot Nothing AndAlso Not _isScriptRunning)
        End If
    End Sub

    Private Async Sub OnDrawerRunScriptClick(sender As Object, e As EventArgs)
        Dim entry = TryCast(cmbDrawerScripts?.SelectedItem, ProjectScriptEntry)
        If entry Is Nothing OrElse _isScriptRunning Then Return
        Await RunProjectScriptAsync(entry)
        If IsDisposed Then Return
    End Sub

    Private Async Function RunProjectScriptAsync(entry As ProjectScriptEntry) As Task
        If entry Is Nothing OrElse _isScriptRunning OrElse IsDisposed Then Return

        If entry.IsDestructive Then
            Dim prompt = $"This command may perform a deploy, release, publish, or destructive action:{Environment.NewLine}{Environment.NewLine}" &
                         $"{entry.Name}{Environment.NewLine}{entry.CommandLine}{Environment.NewLine}{Environment.NewLine}" &
                         If(entry.DestructiveReason.Length > 0, entry.DestructiveReason & Environment.NewLine & Environment.NewLine, "") &
                         "Do you want to run it?"
            Dim answer = MessageBox.Show(Me, prompt, "Confirm Script Execution", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2)
            If answer <> DialogResult.Yes Then Return
        End If

        ShowDrawerTab(ProjectDrawerTab.Scripts, expandIfCollapsed:=True)
        _isScriptRunning = True
        _scriptCancelled = False
        _lastDrawerRunRecord = Nothing
        _lastDrawerRunLog = ""
        Dim startedUtc = DateTimeOffset.UtcNow
        Dim runId = "drawer-" & Guid.NewGuid().ToString("N").Substring(0, 12)
        Dim finalVerdict As LauncherRunVerdict = LauncherRunVerdict.Failed
        Dim finalExit As Integer? = Nothing
        _scriptStopwatch = Stopwatch.StartNew()
        _scriptCts = New CancellationTokenSource()
        txtDrawerScriptOutput.Clear()
        lblDrawerScriptStatus.Text = ""
        lblDrawerScriptElapsed.Text = "00:00"
        SetScriptVerdictBadge("running", "Running..")
        UpdateScriptButtons()
        EnsureDrawerTimerState()

        AppendScriptOutputLine($"> [{entry.SourceKind}] {entry.CommandLine}")

        Dim encoded = ProjectWorkspaceState.BuildScriptRunnerEncodedCommand(entry)
        Dim workDir = If(Not String.IsNullOrWhiteSpace(entry.WorkingDirectory) AndAlso Directory.Exists(entry.WorkingDirectory), entry.WorkingDirectory, If(_repo IsNot Nothing, _repo.Path, ""))
        Dim psi As New ProcessStartInfo With {
            .FileName = PqCli.PwshExePath,
            .WorkingDirectory = workDir,
            .RedirectStandardInput = True,
            .RedirectStandardOutput = True,
            .RedirectStandardError = True,
            .UseShellExecute = False,
            .CreateNoWindow = True,
            .StandardOutputEncoding = New UTF8Encoding(False),
            .StandardErrorEncoding = New UTF8Encoding(False)
        }
        psi.Environment("NO_COLOR") = "1"
        For Each arg In {"-NoProfile", "-NonInteractive", "-OutputFormat", "Text", "-EncodedCommand", encoded}
            psi.ArgumentList.Add(arg)
        Next

        Dim exitCode = -1
        Try
            Dim proc = Process.Start(psi)
            If proc Is Nothing Then
                SetScriptVerdictBadge("fail", "FAIL (launch)")
                AppendScriptOutputLine("Failed to start pwsh process.")
                Return
            End If
            _runningScriptProcess = proc
            proc.StandardInput.Close()

            Dim outTask = PumpStreamLinesAsync(proc.StandardOutput, isError:=False)
            Dim errTask = PumpStreamLinesAsync(proc.StandardError, isError:=True)

            Await proc.WaitForExitAsync(_scriptCts.Token)
            If IsDisposed Then Return
            Await Task.WhenAll(outTask, errTask)
            If IsDisposed Then Return
            exitCode = proc.ExitCode

            If _scriptCancelled Then
                finalVerdict = LauncherRunVerdict.Cancelled
                SetScriptVerdictBadge("cancelled", "Cancelled")
            ElseIf exitCode = 0 Then
                finalVerdict = LauncherRunVerdict.Passed
                finalExit = exitCode
                SetScriptVerdictBadge("pass", "PASS (exit 0)")
            Else
                finalVerdict = LauncherRunVerdict.Failed
                finalExit = exitCode
                SetScriptVerdictBadge("fail", $"FAIL (exit {exitCode.ToString(CultureInfo.InvariantCulture)})")
            End If
        Catch ex As OperationCanceledException
            If IsDisposed Then Return
            finalVerdict = LauncherRunVerdict.Cancelled
            StopRunningScriptProcess()
            SetScriptVerdictBadge("cancelled", "Cancelled")
            AppendScriptOutputLine("[cancelled by user]")
        Catch ex As Exception
            If IsDisposed Then Return
            finalVerdict = LauncherRunVerdict.Failed
            SetScriptVerdictBadge("fail", "FAIL (error)")
            AppendScriptOutputLine($"[error] {ex.Message}")
        Finally
            If _scriptStopwatch IsNot Nothing Then _scriptStopwatch.Stop()
            If _runningScriptProcess IsNot Nothing Then
                Try
                    _runningScriptProcess.Dispose()
                Catch
                End Try
                _runningScriptProcess = Nothing
            End If
            If _scriptCts IsNot Nothing Then
                _scriptCts.Dispose()
                _scriptCts = Nothing
            End If
            _isScriptRunning = False
            If Not IsDisposed Then
                Dim matchedAction As LauncherAction = Nothing
                If Not String.IsNullOrWhiteSpace(entry.Id) Then _drawerLauncherActions.TryGetValue(entry.Id, matchedAction)
                Dim rec = LauncherCommandProvider.BuildDrawerRunRecord(_repoKey, If(_repo IsNot Nothing, _repo.Path, ""), entry, matchedAction, runId, finalVerdict, finalExit, startedUtc, DateTimeOffset.UtcNow)
                Dim logText = If(txtDrawerScriptOutput IsNot Nothing, txtDrawerScriptOutput.Text, "")
                Try
                    _lastDrawerRunRecord = LauncherHistoryStore.AddRun(rec, logText)
                Catch
                    _lastDrawerRunRecord = rec
                End Try
                _lastDrawerRunLog = logText
                If _scriptStopwatch IsNot Nothing AndAlso lblDrawerScriptElapsed IsNot Nothing Then
                    lblDrawerScriptElapsed.Text = FormatScriptElapsed(_scriptStopwatch.Elapsed)
                End If
                UpdateScriptButtons()
                UpdateDrawerHeaderStatus()
                EnsureDrawerTimerState()
            End If
        End Try
    End Function

    Private Async Function PumpStreamLinesAsync(reader As StreamReader, isError As Boolean) As Task
        Try
            While True
                Dim line = Await reader.ReadLineAsync()
                If IsDisposed OrElse line Is Nothing Then Exit While
                Dim clean = PqCli.StripAnsi(line)
                Dim formatted = If(isError AndAlso clean.Length > 0, "[stderr] " & clean, clean)
                QueueAppendScriptOutput(formatted)
            End While
        Catch
        End Try
    End Function

    Private Sub QueueAppendScriptOutput(line As String)
        If IsDisposed OrElse txtDrawerScriptOutput Is Nothing Then Return
        If InvokeRequired Then
            Try
                BeginInvoke(New Action(Sub()
                                           If Not IsDisposed Then AppendScriptOutputLine(line)
                                       End Sub))
            Catch
            End Try
        Else
            AppendScriptOutputLine(line)
        End If
    End Sub

    Private Sub AppendScriptOutputLine(line As String)
        If txtDrawerScriptOutput Is Nothing OrElse IsDisposed Then Return
        Dim text = If(line, "") & Environment.NewLine
        If txtDrawerScriptOutput.TextLength + text.Length > MaxScriptOutputChars Then
            Dim keepFrom = Math.Max(0, txtDrawerScriptOutput.TextLength - (MaxScriptOutputChars \ 2))
            txtDrawerScriptOutput.Text = "[older output trimmed]" & Environment.NewLine & txtDrawerScriptOutput.Text.Substring(keepFrom)
        End If
        txtDrawerScriptOutput.AppendText(text)
        If btnDrawerCopyLog IsNot Nothing Then
            btnDrawerCopyLog.Enabled = (txtDrawerScriptOutput.TextLength > 0)
        End If
    End Sub

    Private Sub OnDrawerCancelScriptClick(sender As Object, e As EventArgs)
        If Not _isScriptRunning Then Return
        _scriptCancelled = True
        Try
            _scriptCts?.Cancel()
        Catch
        End Try
        StopRunningScriptProcess()
        SetScriptVerdictBadge("cancelled", "Cancelled")
        lblDrawerScriptStatus.Text = "Cancellation requested."
    End Sub

    Private Sub StopRunningScriptProcess()
        Dim proc = _runningScriptProcess
        If proc Is Nothing Then Return
        Try
            If Not proc.HasExited Then
                proc.Kill(entireProcessTree:=True)
            End If
        Catch
        End Try
    End Sub

    Private Sub OnDrawerCopyLogClick(sender As Object, e As EventArgs)
        If txtDrawerScriptOutput Is Nothing OrElse txtDrawerScriptOutput.TextLength = 0 Then Return
        Try
            Clipboard.SetText(txtDrawerScriptOutput.Text)
            If lblDrawerScriptStatus IsNot Nothing Then
                lblDrawerScriptStatus.Text = "Copied log to clipboard."
            End If
        Catch ex As Exception
            If lblDrawerScriptStatus IsNot Nothing Then
                lblDrawerScriptStatus.Text = $"Copy failed: {ex.Message}"
            End If
        End Try
    End Sub

    Private Sub OnDrawerOpenLauncherClick(sender As Object, e As EventArgs)
        If _callbacks.OpenBuildLauncher IsNot Nothing Then
            _callbacks.OpenBuildLauncher.Invoke(_repoKey)
        Else
            Dim launcher As New FormBuildLauncher(_repoKey)
            launcher.Show()
        End If
    End Sub

    Private Sub OnDrawerCreateBugClick(sender As Object, e As EventArgs)
        If _lastDrawerRunRecord IsNot Nothing Then LauncherPostRunService.CreateBugTicketFromFailure(Me, _lastDrawerRunRecord, _lastDrawerRunLog)
    End Sub

    Private Sub OnDrawerAskAiFixClick(sender As Object, e As EventArgs)
        If _lastDrawerRunRecord IsNot Nothing Then LauncherPostRunService.AskAiSessionToFixFailure(Me, _lastDrawerRunRecord, If(_repo IsNot Nothing, _repo.Path, ""), _lastDrawerRunLog)
    End Sub

    Private Sub UpdateScriptButtons()
        Dim hasSelection = (cmbDrawerScripts IsNot Nothing AndAlso cmbDrawerScripts.SelectedItem IsNot Nothing)
        Dim canTriage = (Not _isScriptRunning AndAlso _lastDrawerRunRecord IsNot Nothing AndAlso (_lastDrawerRunRecord.Verdict = LauncherRunVerdict.Failed OrElse _lastDrawerRunRecord.Verdict = LauncherRunVerdict.TimedOut OrElse _lastDrawerRunRecord.Verdict = LauncherRunVerdict.Cancelled))
        If btnDrawerRunScript IsNot Nothing Then btnDrawerRunScript.Enabled = (hasSelection AndAlso Not _isScriptRunning)
        If btnDrawerCancelScript IsNot Nothing Then btnDrawerCancelScript.Enabled = _isScriptRunning
        If btnDrawerRediscoverScripts IsNot Nothing Then btnDrawerRediscoverScripts.Enabled = Not _isScriptRunning
        If btnDrawerCopyLog IsNot Nothing AndAlso txtDrawerScriptOutput IsNot Nothing Then btnDrawerCopyLog.Enabled = (txtDrawerScriptOutput.TextLength > 0)
        If btnDrawerCreateBug IsNot Nothing Then
            btnDrawerCreateBug.Visible = canTriage : btnDrawerCreateBug.Enabled = canTriage
        End If
        If btnDrawerAskAiFix IsNot Nothing Then
            btnDrawerAskAiFix.Visible = canTriage : btnDrawerAskAiFix.Enabled = canTriage
        End If
    End Sub

    Private Sub SetScriptVerdictBadge(kind As String, text As String)
        _scriptVerdictKind = kind
        _scriptVerdictText = text
        If lblDrawerScriptVerdict Is Nothing Then Return
        lblDrawerScriptVerdict.Text = text
        ApplyScriptVerdictColors()
        UpdateDrawerHeaderStatus()
    End Sub

    Private Sub ApplyScriptVerdictColors()
        If lblDrawerScriptVerdict Is Nothing Then Return
        Dim dark = ThemeService.IsDark
        Select Case _scriptVerdictKind
            Case "pass"
                ApplyBadgeColors(lblDrawerScriptVerdict, BadgeGreenLightBack, BadgeGreenLightFore, BadgeGreenDarkBack, BadgeGreenDarkFore, dark)
            Case "fail"
                ApplyBadgeColors(lblDrawerScriptVerdict, BadgeDangerLightBack, BadgeDangerLightFore, BadgeDangerDarkBack, BadgeDangerDarkFore, dark)
            Case "running"
                ApplyBadgeColors(lblDrawerScriptVerdict, BadgeInfoLightBack, BadgeInfoLightFore, BadgeInfoDarkBack, BadgeInfoDarkFore, dark)
            Case "cancelled"
                ApplyBadgeColors(lblDrawerScriptVerdict, MainForm.HeldLightBack, MainForm.HeldLightFore, MainForm.HeldDarkBack, MainForm.HeldDarkFore, dark)
            Case Else
                ApplyBadgeColors(lblDrawerScriptVerdict, BadgeNeutralLightBack, BadgeNeutralLightFore, BadgeNeutralDarkBack, BadgeNeutralDarkFore, dark)
        End Select
    End Sub

    Private Shared Function FormatScriptElapsed(elapsed As TimeSpan) As String
        Dim safe = If(elapsed < TimeSpan.Zero, TimeSpan.Zero, elapsed)
        If safe.TotalHours >= 1.0 Then
            Return String.Format(CultureInfo.InvariantCulture, "{0:00}:{1:00}:{2:00}", CInt(Math.Floor(safe.TotalHours)), safe.Minutes, safe.Seconds)
        End If
        Return String.Format(CultureInfo.InvariantCulture, "{0:00}:{1:00}", safe.Minutes, safe.Seconds)
    End Function

    ' ---- Changes section ----

    Private Async Sub RefreshGitChangesAsync()
        If IsDisposed OrElse _isLoadingChanges OrElse _repo Is Nothing Then Return
        _isLoadingChanges = True
        If lblDrawerChangesSummary IsNot Nothing Then
            lblDrawerChangesSummary.Text = "Checking git changes.."
        End If
        If btnDrawerRefreshChanges IsNot Nothing Then btnDrawerRefreshChanges.Enabled = False

        Dim repoPathArg = _repo.Path
        Try
            Dim snap = Await Task.Run(Function() ReadGitChangesBlocking(repoPathArg))
            If IsDisposed Then Return
            _lastGitChanges = snap
            RenderGitChanges(snap)
        Catch ex As Exception
            If IsDisposed Then Return
            Dim errSnap As New ProjectGitChangesSnapshot With {
                .IsGitRepo = True,
                .HasError = True,
                .ErrorMessage = ex.Message,
                .CheckedAt = DateTimeOffset.Now
            }
            _lastGitChanges = errSnap
            RenderGitChanges(errSnap)
        Finally
            _isLoadingChanges = False
            If Not IsDisposed AndAlso btnDrawerRefreshChanges IsNot Nothing Then
                btnDrawerRefreshChanges.Enabled = True
            End If
        End Try
    End Sub

    Private Shared Function ReadGitChangesBlocking(repoPath As String) As ProjectGitChangesSnapshot
        If String.IsNullOrWhiteSpace(repoPath) OrElse Not Directory.Exists(repoPath) Then
            Return New ProjectGitChangesSnapshot With {
                .IsGitRepo = False,
                .HasError = False,
                .CheckedAt = DateTimeOffset.Now
            }
        End If

        Dim psi As New ProcessStartInfo With {
            .FileName = "git",
            .RedirectStandardOutput = True,
            .RedirectStandardError = True,
            .UseShellExecute = False,
            .CreateNoWindow = True,
            .StandardOutputEncoding = New UTF8Encoding(False),
            .StandardErrorEncoding = New UTF8Encoding(False)
        }
        psi.ArgumentList.Add("-C")
        psi.ArgumentList.Add(repoPath)
        psi.ArgumentList.Add("status")
        psi.ArgumentList.Add("--porcelain")

        Try
            Using proc = Process.Start(psi)
                If proc Is Nothing Then
                    Return New ProjectGitChangesSnapshot With {
                        .IsGitRepo = True,
                        .HasError = True,
                        .ErrorMessage = "Failed to start git."
                    }
                End If
                Dim outTask = proc.StandardOutput.ReadToEndAsync()
                Dim errTask = proc.StandardError.ReadToEndAsync()
                If Not proc.WaitForExit(GitStatusTimeoutMs) Then
                    Try
                        proc.Kill(entireProcessTree:=True)
                    Catch
                    End Try
                    Return New ProjectGitChangesSnapshot With {.IsGitRepo = True, .HasError = True, .ErrorMessage = "git status timed out after 10 s."}
                End If
                Dim stdout = outTask.GetAwaiter().GetResult()
                Dim stderr = errTask.GetAwaiter().GetResult()
                Return ProjectWorkspaceState.ParseGitStatusPorcelain(stdout, proc.ExitCode, stderr)
            End Using
        Catch ex As Exception
            Return New ProjectGitChangesSnapshot With {.IsGitRepo = True, .HasError = True, .ErrorMessage = ex.Message}
        End Try
    End Function

    Private Sub RenderGitChanges(snap As ProjectGitChangesSnapshot)
        If snap Is Nothing OrElse IsDisposed Then Return
        Dim dark = ThemeService.IsDark
        If lblDrawerChangesSummary IsNot Nothing Then
            lblDrawerChangesSummary.Text = snap.SummaryText
            If Not snap.IsGitRepo Then
                ApplyBadgeColors(lblDrawerChangesSummary, BadgeNeutralLightBack, BadgeNeutralLightFore, BadgeNeutralDarkBack, BadgeNeutralDarkFore, dark)
            ElseIf snap.HasError Then
                ApplyBadgeColors(lblDrawerChangesSummary, BadgeDangerLightBack, BadgeDangerLightFore, BadgeDangerDarkBack, BadgeDangerDarkFore, dark)
            ElseIf snap.ModifiedCount > 0 Then
                ApplyBadgeColors(lblDrawerChangesSummary, MainForm.HeldLightBack, MainForm.HeldLightFore, MainForm.HeldDarkBack, MainForm.HeldDarkFore, dark)
            Else
                ApplyBadgeColors(lblDrawerChangesSummary, BadgeGreenLightBack, BadgeGreenLightFore, BadgeGreenDarkBack, BadgeGreenDarkFore, dark)
            End If
        End If

        If dgvDrawerChanges IsNot Nothing Then
            dgvDrawerChanges.SuspendLayout()
            Try
                dgvDrawerChanges.Rows.Clear()
                For Each entry In snap.Entries
                    dgvDrawerChanges.Rows.Add(entry.StatusLabel, entry.Code, entry.RelativePath)
                Next
            Finally
                dgvDrawerChanges.ResumeLayout(True)
            End Try
        End If

        Dim canExpand = (snap.IsGitRepo AndAlso Not snap.HasError AndAlso snap.ModifiedCount > 0)
        If Not canExpand Then _changesListExpanded = False
        If btnDrawerToggleChangesList IsNot Nothing Then
            btnDrawerToggleChangesList.Enabled = canExpand
            btnDrawerToggleChangesList.Text = If(_changesListExpanded, "▾ Hide files", "▸ Show files")
        End If
        If dgvDrawerChanges IsNot Nothing Then dgvDrawerChanges.Visible = (_changesListExpanded AndAlso canExpand)
        If tabDrawerChanges IsNot Nothing Then
            tabDrawerChanges.Text = If(Not snap.IsGitRepo, "Changes (n/a)", If(snap.ModifiedCount > 0, $"Changes ({snap.ModifiedCount.ToString(CultureInfo.InvariantCulture)})", "Changes"))
        End If
        UpdateDrawerHeaderStatus()
    End Sub

    Private Sub OnDrawerToggleChangesListClick(sender As Object, e As EventArgs)
        _changesListExpanded = Not _changesListExpanded
        If _lastGitChanges IsNot Nothing Then RenderGitChanges(_lastGitChanges)
    End Sub

    ' ---- Theme ----

    Private Sub ApplyDrawerTheme()
        Dim p = ThemeService.Palette
        Dim dark = ThemeService.IsDark
        If pnlDrawerRoot IsNot Nothing Then pnlDrawerRoot.BackColor = p.WindowBackground
        If pnlDrawerHeader IsNot Nothing Then pnlDrawerHeader.BackColor = p.SurfaceSunken
        If lblDrawerTitle IsNot Nothing Then lblDrawerTitle.ForeColor = p.TextPrimary
        If lblDrawerStatus IsNot Nothing Then lblDrawerStatus.ForeColor = p.TextMuted
        If pnlDrawerSessionsBar IsNot Nothing Then pnlDrawerSessionsBar.BackColor = p.SurfaceRaised
        If pnlDrawerScriptsBar IsNot Nothing Then pnlDrawerScriptsBar.BackColor = p.SurfaceRaised
        If pnlDrawerChangesBar IsNot Nothing Then pnlDrawerChangesBar.BackColor = p.SurfaceRaised
        If lblDrawerSessionsEmpty IsNot Nothing Then lblDrawerSessionsEmpty.ForeColor = p.TextMuted
        If lblDrawerScriptPreview IsNot Nothing Then lblDrawerScriptPreview.ForeColor = p.TextMuted
        If lblDrawerScriptStatus IsNot Nothing Then lblDrawerScriptStatus.ForeColor = p.TextMuted
        If lblDrawerScriptElapsed IsNot Nothing Then ApplyBadgeColors(lblDrawerScriptElapsed, BadgeNeutralLightBack, BadgeNeutralLightFore, BadgeNeutralDarkBack, BadgeNeutralDarkFore, dark)
        If txtDrawerScriptOutput IsNot Nothing Then
            txtDrawerScriptOutput.BackColor = p.ConsoleBackground
            txtDrawerScriptOutput.ForeColor = p.ConsoleText
        End If
        ApplyScriptVerdictColors()
        If _lastGitChanges IsNot Nothing Then RenderGitChanges(_lastGitChanges)
        UpdateDrawerHeaderStatus()
    End Sub
End Class
