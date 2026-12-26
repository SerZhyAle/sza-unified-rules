Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Linq
Imports System.Windows.Forms

''' <summary>
''' Outcome returned by SessionLauncher entry points after showing the launch dialog or resuming a session.
''' </summary>
Public Class SessionLauncherResult
    Public Property Cancelled As Boolean = False
    Public Property Launched As Boolean = False
    Public Property Record As SessionRecord
    Public Property LaunchResult As SessionHostLaunchResult
    Public Property Command As SessionCommandSpec
    Public Property YieldMarkerPath As String = ""
    Public Property ErrorMessage As String = ""
End Class

''' <summary>
''' Reusable selective session launch and resume entry points shared across MainForm,
''' FormProjectWorkspace (CANONR-0929), Ticket Workbench (CANONR-0933), and Inbox/Quiz (CANONR-0937).
''' Owns SessionRegistry launch calls and SessionYieldController marker lifecycle.
''' </summary>
Public NotInheritable Class SessionLauncher
    Public Shared Event SessionLaunched As EventHandler(Of SessionLauncherResult)

    Private Sub New()
    End Sub

    Public Shared Function ShowForTicket(
        owner As IWin32Window,
        repoKey As String,
        repoPath As String,
        ticketId As String,
        Optional ticketTitle As String = "",
        Optional preflightOptions As SessionPreflightOptions = Nothing,
        Optional registry As SessionRegistry = Nothing,
        Optional yieldController As SessionYieldController = Nothing,
        Optional portfolioRoot As String = Nothing,
        Optional defaultRuntime As SessionRuntimeKind? = Nothing,
        Optional defaultPresetId As String = "",
        Optional logMessage As Action(Of String) = Nothing,
        Optional openSessionsPanel As Action = Nothing,
        Optional hostOverride As ISessionHostAdapter = Nothing
    ) As SessionLauncherResult
        Using dlg As New FormSessionLaunch(
            SessionScopeKind.Ticket,
            repoKey,
            repoPath,
            ticketId,
            ticketTitle,
            preflightOptions,
            portfolioRoot,
            defaultRuntime,
            defaultPresetId)
            If dlg.ShowDialog(owner) <> DialogResult.OK OrElse dlg.ResultRequest Is Nothing Then
                Return New SessionLauncherResult With {.Cancelled = True}
            End If

            Dim result = ExecuteLaunch(
                dlg.ResultRequest,
                dlg.ResultPreset,
                dlg.ResultHoldRobots,
                dlg.ResultExplicitYieldChoice,
                registry,
                yieldController,
                logMessage,
                openSessionsPanel,
                hostOverride)

            If Not result.Launched AndAlso owner IsNot Nothing Then
                MessageBox.Show(
                    owner,
                    If(String.IsNullOrWhiteSpace(result.ErrorMessage), "Could not start the selected session.", result.ErrorMessage),
                    "Start Session",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Warning)
            End If
            Return result
        End Using
    End Function

    Public Shared Function ShowForProject(
        owner As IWin32Window,
        repoKey As String,
        repoPath As String,
        Optional preflightOptions As SessionPreflightOptions = Nothing,
        Optional registry As SessionRegistry = Nothing,
        Optional yieldController As SessionYieldController = Nothing,
        Optional portfolioRoot As String = Nothing,
        Optional defaultRuntime As SessionRuntimeKind? = Nothing,
        Optional defaultPresetId As String = "",
        Optional logMessage As Action(Of String) = Nothing,
        Optional openSessionsPanel As Action = Nothing,
        Optional hostOverride As ISessionHostAdapter = Nothing,
        Optional initialCustomPrompt As String = ""
    ) As SessionLauncherResult
        Using dlg As New FormSessionLaunch(
            SessionScopeKind.Project,
            repoKey,
            repoPath,
            "",
            "",
            preflightOptions,
            portfolioRoot,
            defaultRuntime,
            defaultPresetId,
            initialCustomPrompt)
            If dlg.ShowDialog(owner) <> DialogResult.OK OrElse dlg.ResultRequest Is Nothing Then
                Return New SessionLauncherResult With {.Cancelled = True}
            End If

            Dim result = ExecuteLaunch(
                dlg.ResultRequest,
                dlg.ResultPreset,
                dlg.ResultHoldRobots,
                dlg.ResultExplicitYieldChoice,
                registry,
                yieldController,
                logMessage,
                openSessionsPanel,
                hostOverride)

            If Not result.Launched AndAlso owner IsNot Nothing Then
                MessageBox.Show(
                    owner,
                    If(String.IsNullOrWhiteSpace(result.ErrorMessage), "Could not start the project session.", result.ErrorMessage),
                    "New Project Session",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Warning)
            End If
            Return result
        End Using
    End Function

    Public Shared Function ExecuteLaunch(
        request As SessionLaunchRequest,
        Optional preset As SessionPreset = Nothing,
        Optional holdRobots As Boolean? = Nothing,
        Optional explicitYieldChoice As Boolean = True,
        Optional registry As SessionRegistry = Nothing,
        Optional yieldController As SessionYieldController = Nothing,
        Optional logMessage As Action(Of String) = Nothing,
        Optional openSessionsPanel As Action = Nothing,
        Optional hostOverride As ISessionHostAdapter = Nothing
    ) As SessionLauncherResult
        If request Is Nothing Then
            Return New SessionLauncherResult With {
                .Launched = False,
                .ErrorMessage = "Session launch request cannot be null."
            }
        End If

        Dim reg = If(registry, SessionRegistry.DefaultInstance)
        Dim yc = If(yieldController, SessionYieldController.DefaultInstance)
        yc.AttachRegistry(reg)

        Dim launched As (Record As SessionRecord, LaunchResult As SessionHostLaunchResult, Command As SessionCommandSpec)
        Try
            launched = reg.LaunchSession(request, preset, hostOverride)
        Catch ex As Exception
            Dim msg = $"Session launch failed: {ex.Message}"
            logMessage?.Invoke(msg)
            Return New SessionLauncherResult With {
                .Launched = False,
                .ErrorMessage = msg
            }
        End Try

        If launched.LaunchResult IsNot Nothing AndAlso launched.LaunchResult.Success AndAlso launched.Record IsNot Nothing Then
            Dim effectiveHold = If(holdRobots.HasValue, holdRobots.Value, launched.Record.HoldRobots)
            Dim markerPath = ""
            Try
                markerPath = yc.ApplySessionYield(launched.Record, effectiveHold, explicitYieldChoice)
            Catch ex As Exception
                logMessage?.Invoke($"Could not update robot-yield marker for session '{launched.Record.SessionId}': {ex.Message}")
            End Try

            Dim targetLabel = FormatLaunchTarget(launched.Record)
            Dim runtimeLabel = SessionRuntimeMetadata.GetDisplayName(launched.Record.Runtime)
            logMessage?.Invoke($"Started {runtimeLabel} session for {targetLabel} (id: {launched.Record.SessionId}).")

            Dim outcome As New SessionLauncherResult With {
                .Launched = True,
                .Record = launched.Record,
                .LaunchResult = launched.LaunchResult,
                .Command = launched.Command,
                .YieldMarkerPath = markerPath
            }
            RaiseEvent SessionLaunched(Nothing, outcome)
            openSessionsPanel?.Invoke()
            Return outcome
        End If

        Dim errMsg = If(launched.LaunchResult IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(launched.LaunchResult.ErrorMessage),
                        launched.LaunchResult.ErrorMessage,
                        "Session failed to start.")
        logMessage?.Invoke($"Session launch failed: {errMsg}")
        Return New SessionLauncherResult With {
            .Launched = False,
            .Record = launched.Record,
            .LaunchResult = launched.LaunchResult,
            .Command = launched.Command,
            .ErrorMessage = errMsg
        }
    End Function

    Public Shared Function ResumeRecord(
        record As SessionRecord,
        Optional followUpPrompt As String = Nothing,
        Optional preferExternal As Boolean = False,
        Optional registry As SessionRegistry = Nothing,
        Optional yieldController As SessionYieldController = Nothing,
        Optional logMessage As Action(Of String) = Nothing,
        Optional hostOverride As ISessionHostAdapter = Nothing
    ) As SessionLauncherResult
        If record Is Nothing OrElse String.IsNullOrWhiteSpace(record.SessionId) Then
            Return New SessionLauncherResult With {
                .Launched = False,
                .ErrorMessage = "Cannot resume: session record is missing."
            }
        End If

        Dim reg = If(registry, SessionRegistry.DefaultInstance)
        Dim yc = If(yieldController, SessionYieldController.DefaultInstance)
        yc.AttachRegistry(reg)

        Dim resumed As (Record As SessionRecord, LaunchResult As SessionHostLaunchResult, Command As SessionCommandSpec)
        Try
            resumed = reg.ResumeSession(record.SessionId, followUpPrompt, preferExternal, hostOverride)
        Catch ex As Exception
            Dim msg = $"Could not resume session '{record.SessionId}': {ex.Message}"
            logMessage?.Invoke(msg)
            Return New SessionLauncherResult With {
                .Launched = False,
                .ErrorMessage = msg
            }
        End Try

        If resumed.LaunchResult IsNot Nothing AndAlso resumed.LaunchResult.Success AndAlso resumed.Record IsNot Nothing Then
            Dim markerPath = ""
            If resumed.Command IsNot Nothing Then
                Try
                    markerPath = yc.ApplySessionYield(resumed.Record, resumed.Record.HoldRobots, explicitChoice:=True)
                Catch ex As Exception
                    logMessage?.Invoke($"Could not update robot-yield marker for resumed session '{resumed.Record.SessionId}': {ex.Message}")
                End Try
            End If

            Dim targetLabel = FormatLaunchTarget(resumed.Record)
            Dim runtimeLabel = SessionRuntimeMetadata.GetDisplayName(resumed.Record.Runtime)
            Dim verb = If(resumed.Command IsNot Nothing, "Resumed", "Focused active")
            logMessage?.Invoke($"{verb} {runtimeLabel} session for {targetLabel} (id: {resumed.Record.SessionId}).")

            Dim outcome As New SessionLauncherResult With {
                .Launched = True,
                .Record = resumed.Record,
                .LaunchResult = resumed.LaunchResult,
                .Command = resumed.Command,
                .YieldMarkerPath = markerPath
            }
            RaiseEvent SessionLaunched(Nothing, outcome)
            Return outcome
        End If

        Dim errMsg = If(resumed.LaunchResult IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(resumed.LaunchResult.ErrorMessage),
                        resumed.LaunchResult.ErrorMessage,
                        $"Could not resume session '{record.SessionId}'.")
        logMessage?.Invoke(errMsg)
        Return New SessionLauncherResult With {
            .Launched = False,
            .Record = resumed.Record,
            .LaunchResult = resumed.LaunchResult,
            .Command = resumed.Command,
            .ErrorMessage = errMsg
        }
    End Function

    Private Shared Function FormatLaunchTarget(record As SessionRecord) As String
        If record Is Nothing Then Return ""
        If record.Scope = SessionScopeKind.Ticket AndAlso Not String.IsNullOrWhiteSpace(record.TicketId) Then
            Return If(String.IsNullOrWhiteSpace(record.RepoKey), record.TicketId, $"{record.RepoKey}:{record.TicketId}")
        End If
        Return If(String.IsNullOrWhiteSpace(record.RepoKey), record.RepoPath, record.RepoKey)
    End Function
End Class

''' <summary>
''' Modeless, resizable unified Active &amp; Recent Sessions view showing project, ticket,
''' runtime, preset, live elapsed time, WCAG AA state badges, click-to-focus (embedded tab
''' or external window), pop-out action, and one-click Resume on Recent Sessions.
''' </summary>
Public Class FormSessionsPanel
    Inherits Form
    Implements IManagedWindowLayout

    Private ReadOnly _registry As SessionRegistry
    Private ReadOnly _yieldController As SessionYieldController
    Private ReadOnly _reposProvider As Func(Of IEnumerable(Of RepoInfo))
    Private ReadOnly _workersProvider As Func(Of IEnumerable(Of WorkerInfo))
    Private ReadOnly _passesProvider As Func(Of IEnumerable(Of PassInfo))
    Private ReadOnly _openTicketSpec As Action(Of String, String)
    Private ReadOnly _logMessage As Action(Of String)

    Private pnlHeader As Panel
    Private lblSummary As Label
    Private lblHostMode As Label
    Private pnlSessionsToolbar As FlowLayoutPanel
    Private cmbProjectFilter As ComboBox
    Private txtSearch As TextBox
    Private btnFocus As Button
    Private btnPopOut As Button
    Private btnResume As Button
    Private btnTerminate As Button
    Private btnRefresh As Button
    Private btnClearHistory As Button
    Private splitSessions As SplitContainer
    Private pnlActiveHeader As Panel
    Private lblActiveHeader As Label
    Private dgvActive As DataGridView
    Private pnlRecentHeader As Panel
    Private lblRecentHeader As Label
    Private dgvRecent As DataGridView
    Private pnlBottom As Panel
    Private lblActionStatus As Label
    Private chkAutoRefresh As CheckBox
    Private btnClose As Button

    Private _tmrElapsed As Timer
    Private _tmrPoll As Timer
    Private _activeMenu As ContextMenuStrip
    Private _recentMenu As ContextMenuStrip
    Private _tipSessions As ToolTip
    Private _badgeFont As Font
    Private _restoredSplitterDistance As Integer? = Nothing
    Private _isRefreshing As Boolean = False
    Private _isPopulatingFilters As Boolean = False
    Private _themeSubscribed As Boolean = False
    Private _registrySubscribed As Boolean = False
    Private _actionTone As String = "muted"
    Private _activeRecords As New List(Of SessionRecord)()
    Private _recentRecords As New List(Of SessionRecord)()

    Public Sub New(
        Optional registry As SessionRegistry = Nothing,
        Optional yieldController As SessionYieldController = Nothing,
        Optional reposProvider As Func(Of IEnumerable(Of RepoInfo)) = Nothing,
        Optional workersProvider As Func(Of IEnumerable(Of WorkerInfo)) = Nothing,
        Optional passesProvider As Func(Of IEnumerable(Of PassInfo)) = Nothing,
        Optional openTicketSpec As Action(Of String, String) = Nothing,
        Optional logMessage As Action(Of String) = Nothing
    )
        _registry = If(registry, SessionRegistry.DefaultInstance)
        _yieldController = If(yieldController, SessionYieldController.DefaultInstance)
        _reposProvider = reposProvider
        _workersProvider = workersProvider
        _passesProvider = passesProvider
        _openTicketSpec = openTicketSpec
        _logMessage = logMessage
        InitializeComponent()
    End Sub

    Public Shared Function FormatStateBadgeText(state As SessionState) As String
        Select Case state
            Case SessionState.Launching
                Return "Launching"
            Case SessionState.Running
                Return "Running"
            Case SessionState.WaitingForInput
                Return "Waiting for input"
            Case SessionState.Finished
                Return "Finished"
            Case SessionState.Failed
                Return "Failed"
            Case Else
                Return state.ToString()
        End Select
    End Function

    Public Shared Function GetStateBadgeColors(state As SessionState, isDark As Boolean) As (BackColor As Color, ForeColor As Color)
        Select Case state
            Case SessionState.Running
                If isDark Then Return (Color.FromArgb(19, 61, 33), Color.FromArgb(126, 231, 135))
                Return (Color.FromArgb(223, 246, 229), Color.FromArgb(17, 99, 41))
            Case SessionState.WaitingForInput
                If isDark Then Return (Color.FromArgb(68, 48, 12), Color.FromArgb(255, 206, 86))
                Return (Color.FromArgb(255, 243, 205), Color.FromArgb(124, 82, 0))
            Case SessionState.Finished
                If isDark Then Return (Color.FromArgb(42, 48, 56), Color.FromArgb(205, 217, 229))
                Return (Color.FromArgb(234, 238, 242), Color.FromArgb(54, 62, 72))
            Case SessionState.Failed
                If isDark Then Return (Color.FromArgb(73, 25, 28), Color.FromArgb(255, 161, 152))
                Return (Color.FromArgb(255, 235, 233), Color.FromArgb(164, 14, 38))
            Case SessionState.Launching
                If isDark Then Return (Color.FromArgb(19, 48, 82), Color.FromArgb(121, 192, 255))
                Return (Color.FromArgb(221, 244, 255), Color.FromArgb(9, 88, 185))
            Case Else
                If isDark Then Return (Color.FromArgb(42, 48, 56), Color.FromArgb(205, 217, 229))
                Return (Color.FromArgb(234, 238, 242), Color.FromArgb(54, 62, 72))
        End Select
    End Function

    Public Shared Function FormatHostLabel(record As SessionRecord) As String
        If record Is Nothing Then Return ""
        Dim host = SessionHostRegistry.ResolveHost(record.HostId)
        If host IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(host.DisplayName) Then
            Return If(host.IsEmbedded, "Embedded tab", host.DisplayName)
        End If
        If String.Equals(record.HostId, ExternalTerminalSessionHost.DefaultHostId, StringComparison.OrdinalIgnoreCase) Then
            Return "External terminal"
        End If
        Return If(String.IsNullOrWhiteSpace(record.HostId), "External terminal", record.HostId)
    End Function

    Public Shared Function FormatTicketLabel(record As SessionRecord) As String
        If record Is Nothing Then Return ""
        If Not String.IsNullOrWhiteSpace(record.TicketId) Then Return record.TicketId
        Return If(record.Scope = SessionScopeKind.Project, "(project)", "")
    End Function

    Public Shared Function MatchesFilter(record As SessionRecord, projectFilter As String, searchText As String) As Boolean
        If record Is Nothing Then Return False
        Dim proj = If(projectFilter, "").Trim()
        If proj.Length > 0 AndAlso Not String.Equals(proj, "All projects", StringComparison.OrdinalIgnoreCase) Then
            If Not String.Equals(If(record.RepoKey, "").Trim(), proj, StringComparison.OrdinalIgnoreCase) Then
                Return False
            End If
        End If

        Dim needle = If(searchText, "").Trim()
        If needle.Length = 0 Then Return True

        For Each field In {
            record.RepoKey,
            record.TicketId,
            record.TicketTitle,
            record.PresetName,
            record.PromptSummary,
            record.StatusDetail,
            SessionRuntimeMetadata.GetDisplayName(record.Runtime),
            FormatStateBadgeText(record.State)
        }
            If Not String.IsNullOrEmpty(field) AndAlso field.IndexOf(needle, StringComparison.OrdinalIgnoreCase) >= 0 Then
                Return True
            End If
        Next
        Return False
    End Function

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        Me.Text = "Active & Recent Sessions"
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(1040, 640)
        Me.MinimumSize = New Size(760, 460)
        Me.FormBorderStyle = FormBorderStyle.Sizable
        Me.MaximizeBox = True
        Me.MinimizeBox = True
        Me.ShowInTaskbar = True
        Me.StartPosition = FormStartPosition.CenterScreen
        Me.KeyPreview = True
        Me.Font = New Font("Segoe UI", 9.0F)
        _tipSessions = New ToolTip()

        pnlHeader = New Panel With {
            .Name = "pnlLeftHeaderSessions",
            .Dock = DockStyle.Top,
            .Height = 40,
            .Padding = New Padding(12, 6, 12, 6)
        }

        lblSummary = New Label With {
            .Name = "lblSummary",
            .Dock = DockStyle.Fill,
            .AutoSize = False,
            .AutoEllipsis = True,
            .UseMnemonic = False,
            .Font = New Font("Segoe UI", 9.5F, FontStyle.Bold),
            .TextAlign = ContentAlignment.MiddleLeft,
            .Text = "Loading sessions.."
        }

        lblHostMode = New Label With {
            .Name = "lblHostMode",
            .Dock = DockStyle.Right,
            .AutoSize = True,
            .UseMnemonic = False,
            .TextAlign = ContentAlignment.MiddleRight,
            .Padding = New Padding(12, 4, 0, 0),
            .Text = ""
        }
        pnlHeader.Controls.Add(lblSummary)
        pnlHeader.Controls.Add(lblHostMode)

        pnlSessionsToolbar = New FlowLayoutPanel With {
            .Name = "pnlSessionsToolbar",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .WrapContents = True,
            .Padding = New Padding(10, 6, 10, 6)
        }

        cmbProjectFilter = New ComboBox With {
            .Name = "cmbProjectFilter",
            .DropDownStyle = ComboBoxStyle.DropDownList,
            .Width = 150,
            .Margin = New Padding(0, 3, 6, 2),
            .AccessibleName = "Filter sessions by project"
        }
        cmbProjectFilter.Items.Add("All projects")
        cmbProjectFilter.SelectedIndex = 0
        AddHandler cmbProjectFilter.SelectedIndexChanged, AddressOf OnFilterChanged

        txtSearch = New TextBox With {
            .Name = "txtSearch",
            .Width = 190,
            .PlaceholderText = "Search ticket, preset, runtime..",
            .Margin = New Padding(0, 3, 10, 2),
            .AccessibleName = "Search sessions"
        }
        AddHandler txtSearch.TextChanged, AddressOf OnFilterChanged

        btnFocus = CreateToolbarButton("btnFocus", "&Focus", "Focus the selected active session window or embedded tab")
        AddHandler btnFocus.Click, Sub() FocusActiveRecord(SelectedActiveRecord())

        btnPopOut = CreateToolbarButton("btnPopOut", "&Pop Out", "Pop out the selected active session into an external terminal window")
        AddHandler btnPopOut.Click, Sub() PopOutActiveRecord(SelectedActiveRecord())

        btnResume = CreateToolbarButton("btnResume", "&Resume", "Resume the selected recent session in one click")
        AddHandler btnResume.Click, Sub() ResumeRecentRecord(SelectedRecentRecord())

        btnTerminate = CreateToolbarButton("btnTerminate", "&Stop", "Stop the selected active session process")
        AddHandler btnTerminate.Click, Sub() TerminateActiveRecord(SelectedActiveRecord())

        btnRefresh = CreateToolbarButton("btnRefresh", "↻ &Refresh", "Refresh session states and discover active external sessions (F5)")
        AddHandler btnRefresh.Click, Sub() RequestRefresh()

        btnClearHistory = CreateToolbarButton("btnClearHistory", "Clear Recent", "Clear the bounded Recent Sessions history list")
        AddHandler btnClearHistory.Click, AddressOf BtnClearHistory_Click

        pnlSessionsToolbar.Controls.AddRange({cmbProjectFilter, txtSearch, btnFocus, btnPopOut, btnResume, btnTerminate, btnRefresh, btnClearHistory})

        splitSessions = New SplitContainer With {
            .Name = "splitSessions",
            .Orientation = Orientation.Horizontal,
            .Dock = DockStyle.Fill,
            .SplitterWidth = 5,
            .Size = New Size(1040, 480),
            .SplitterDistance = 240
        }

        ' Active Sessions pane
        pnlActiveHeader = New Panel With {
            .Name = "pnlLeftHeaderActiveSessions",
            .Dock = DockStyle.Top,
            .Height = 28,
            .Padding = New Padding(10, 4, 10, 4)
        }
        lblActiveHeader = New Label With {
            .Name = "lblActiveHeader",
            .Dock = DockStyle.Fill,
            .UseMnemonic = False,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .TextAlign = ContentAlignment.MiddleLeft,
            .Text = "Active Sessions (click a row to focus)"
        }
        pnlActiveHeader.Controls.Add(lblActiveHeader)

        dgvActive = CreateSessionGrid("dgvActive", "Active sessions")
        ConfigureActiveColumns()
        ThemeService.EnableDoubleBuffering(dgvActive)
        AddHandler dgvActive.SelectionChanged, Sub() UpdateButtonStates()
        AddHandler dgvActive.CellClick, AddressOf DgvActive_CellClick
        AddHandler dgvActive.CellMouseUp, AddressOf DgvActive_CellMouseUp

        splitSessions.Panel1.Controls.Add(dgvActive)
        splitSessions.Panel1.Controls.Add(pnlActiveHeader)

        ' Recent Sessions pane
        pnlRecentHeader = New Panel With {
            .Name = "pnlLeftHeaderRecentSessions",
            .Dock = DockStyle.Top,
            .Height = 28,
            .Padding = New Padding(10, 4, 10, 4)
        }
        lblRecentHeader = New Label With {
            .Name = "lblRecentHeader",
            .Dock = DockStyle.Fill,
            .UseMnemonic = False,
            .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold),
            .TextAlign = ContentAlignment.MiddleLeft,
            .Text = "Recent Sessions (click Resume or double-click a row)"
        }
        pnlRecentHeader.Controls.Add(lblRecentHeader)

        dgvRecent = CreateSessionGrid("dgvRecent", "Recent sessions")
        ConfigureRecentColumns()
        ThemeService.EnableDoubleBuffering(dgvRecent)
        AddHandler dgvRecent.SelectionChanged, Sub() UpdateButtonStates()
        AddHandler dgvRecent.CellClick, AddressOf DgvRecent_CellClick
        AddHandler dgvRecent.CellDoubleClick, AddressOf DgvRecent_CellDoubleClick
        AddHandler dgvRecent.CellMouseUp, AddressOf DgvRecent_CellMouseUp

        splitSessions.Panel2.Controls.Add(dgvRecent)
        splitSessions.Panel2.Controls.Add(pnlRecentHeader)

        ' Bottom bar
        pnlBottom = New Panel With {
            .Name = "pnlBottom",
            .Dock = DockStyle.Bottom,
            .Size = New Size(Me.ClientSize.Width, 46),
            .Padding = New Padding(12, 7, 12, 7)
        }
        pnlBottom.SuspendLayout()

        chkAutoRefresh = New CheckBox With {
            .Name = "chkAutoRefresh",
            .Text = "Auto-refresh (4s)",
            .Dock = DockStyle.Left,
            .AutoSize = True,
            .Checked = True,
            .Padding = New Padding(0, 6, 12, 0),
            .AccessibleName = "Automatically poll session states every 4 seconds"
        }
        AddHandler chkAutoRefresh.CheckedChanged, AddressOf ChkAutoRefresh_CheckedChanged

        lblActionStatus = New Label With {
            .Name = "lblActionStatus",
            .Dock = DockStyle.Fill,
            .AutoSize = False,
            .AutoEllipsis = True,
            .UseMnemonic = False,
            .TextAlign = ContentAlignment.MiddleLeft,
            .Padding = New Padding(8, 0, 12, 0),
            .AccessibleName = "Session action status"
        }

        btnClose = New Button With {
            .Name = "btnClose",
            .Text = "Close",
            .Dock = DockStyle.Right,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(88, 32),
            .Padding = New Padding(12, 0, 12, 0),
            .AccessibleName = "Close sessions window",
            .AccessibleRole = AccessibleRole.PushButton
        }
        AddHandler btnClose.Click, Sub() Me.Close()

        ' WinForms docks from the back of Controls forward: btnClose (Right), chkAutoRefresh (Left), lblActionStatus (Fill).
        pnlBottom.Controls.AddRange({lblActionStatus, chkAutoRefresh, btnClose})

        Me.Controls.Add(splitSessions)
        Me.Controls.Add(pnlBottom)
        Me.Controls.Add(pnlSessionsToolbar)
        Me.Controls.Add(pnlHeader)

        Me.CancelButton = btnClose

        _tmrElapsed = New Timer With {.Interval = 1000, .Enabled = False}
        AddHandler _tmrElapsed.Tick, AddressOf OnElapsedTick

        _tmrPoll = New Timer With {.Interval = 4000, .Enabled = False}
        AddHandler _tmrPoll.Tick, Sub() RequestRefresh()

        pnlBottom.ResumeLayout(False)
        pnlBottom.PerformLayout()
        Me.ResumeLayout(False)
        Me.PerformLayout()
    End Sub

    Private Function CreateToolbarButton(name As String, text As String, tip As String) As Button
        Dim btn As New Button With {
            .Name = name,
            .Text = text,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(72, 30),
            .Padding = New Padding(8, 0, 8, 0),
            .Margin = New Padding(0, 1, 6, 1),
            .AccessibleRole = AccessibleRole.PushButton
        }
        btn.AccessibleName = text.Replace("&", "")
        If _tipSessions IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(tip) Then
            _tipSessions.SetToolTip(btn, tip)
        End If
        Return btn
    End Function

    Private Shared Function CreateSessionGrid(name As String, accessibleName As String) As DataGridView
        Return New DataGridView With {
            .Name = name,
            .Dock = DockStyle.Fill,
            .ReadOnly = True,
            .AllowUserToAddRows = False,
            .AllowUserToDeleteRows = False,
            .AllowUserToResizeColumns = True,
            .AllowUserToResizeRows = False,
            .RowHeadersVisible = False,
            .SelectionMode = DataGridViewSelectionMode.FullRowSelect,
            .MultiSelect = False,
            .AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.None,
            .BorderStyle = BorderStyle.None,
            .AccessibleName = accessibleName
        }
    End Function

    Private Sub ConfigureActiveColumns()
        dgvActive.Columns.Clear()
        AddTextColumn(dgvActive, "colActState", "State", 132, "Current session lifecycle state")
        AddTextColumn(dgvActive, "colActProject", "Project", 110, "Repository key")
        AddTextColumn(dgvActive, "colActTicket", "Ticket", 105, "Ticket ID or project scope")
        AddTextColumn(dgvActive, "colActRuntime", "Runtime", 105, "AI runtime or robot pass")
        AddTextColumn(dgvActive, "colActPreset", "Preset", 145, "Selected workflow preset")
        AddTextColumn(dgvActive, "colActElapsed", "Elapsed", 82, "Live elapsed time since start")
        AddTextColumn(dgvActive, "colActHost", "Host", 118, "Embedded tab or external terminal")
        AddTextColumn(dgvActive, "colActDetail", "Detail", 160, "Latest status detail or prompt summary")
        AddButtonColumn(dgvActive, "colActPopOut", "Pop Out", 76, "Pop this session out into an external terminal")
        Dim detailCol = dgvActive.Columns("colActDetail")
        If detailCol IsNot Nothing Then
            detailCol.AutoSizeMode = DataGridViewAutoSizeColumnMode.Fill
            detailCol.MinimumWidth = dgvActive.LogicalToDeviceUnits(100)
        End If
    End Sub

    Private Sub ConfigureRecentColumns()
        dgvRecent.Columns.Clear()
        AddTextColumn(dgvRecent, "colRecState", "State", 132, "Final session state")
        AddTextColumn(dgvRecent, "colRecProject", "Project", 110, "Repository key")
        AddTextColumn(dgvRecent, "colRecTicket", "Ticket", 105, "Ticket ID or project scope")
        AddTextColumn(dgvRecent, "colRecRuntime", "Runtime", 105, "AI runtime or robot pass")
        AddTextColumn(dgvRecent, "colRecPreset", "Preset", 145, "Workflow preset used")
        AddTextColumn(dgvRecent, "colRecElapsed", "Duration", 82, "Total session duration")
        AddTextColumn(dgvRecent, "colRecEnded", "Ended", 115, "Local time when the session finished")
        AddTextColumn(dgvRecent, "colRecDetail", "Summary", 150, "Status detail or prompt summary")
        AddButtonColumn(dgvRecent, "colRecResume", "Resume", 78, "Resume this session in one click")
        Dim detailCol = dgvRecent.Columns("colRecDetail")
        If detailCol IsNot Nothing Then
            detailCol.AutoSizeMode = DataGridViewAutoSizeColumnMode.Fill
            detailCol.MinimumWidth = dgvRecent.LogicalToDeviceUnits(100)
        End If
    End Sub

    Private Shared Sub AddTextColumn(grid As DataGridView, name As String, header As String, width As Integer, tip As String)
        grid.Columns.Add(name, header)
        Dim col = grid.Columns(name)
        col.Width = grid.LogicalToDeviceUnits(width)
        col.MinimumWidth = grid.LogicalToDeviceUnits(48)
        col.SortMode = DataGridViewColumnSortMode.NotSortable
        col.ToolTipText = tip
    End Sub

    Private Shared Sub AddButtonColumn(grid As DataGridView, name As String, text As String, width As Integer, tip As String)
        Dim col As New DataGridViewButtonColumn With {
            .Name = name,
            .HeaderText = "",
            .Text = text,
            .UseColumnTextForButtonValue = True,
            .FlatStyle = FlatStyle.Flat,
            .Width = grid.LogicalToDeviceUnits(width),
            .MinimumWidth = grid.LogicalToDeviceUnits(64),
            .SortMode = DataGridViewColumnSortMode.NotSortable,
            .ToolTipText = tip
        }
        grid.Columns.Add(col)
    End Sub

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)
        _badgeFont = New Font(dgvActive.Font, FontStyle.Bold)
        If Not WindowManager.TryRestoreWindowLayout(Me, WindowManager.KindSessions) Then
            UiState.ApplyWindowBoundsSafely(Me, Nothing)
            ApplySplitterDistance(_restoredSplitterDistance)
        End If
    End Sub

    Public Sub ApplyWindowLayout(layout As WindowLayoutData) Implements IManagedWindowLayout.ApplyWindowLayout
        If layout Is Nothing Then Return
        WindowLayoutStore.ApplyGridColumns(layout, dgvActive, "dgvActive", 40)
        WindowLayoutStore.ApplyGridColumns(layout, dgvRecent, "dgvRecent", 40)

        Dim savedSplit As Integer = 0
        If layout.SplitterDistances IsNot Nothing AndAlso layout.SplitterDistances.TryGetValue("splitSessions", savedSplit) AndAlso savedSplit > 0 Then
            _restoredSplitterDistance = savedSplit
            ApplySplitterDistance(_restoredSplitterDistance)
        End If

        Dim autoText As String = ""
        If layout.ActiveFilters IsNot Nothing AndAlso layout.ActiveFilters.TryGetValue("autoRefresh", autoText) Then
            Dim autoVal As Boolean
            If Boolean.TryParse(autoText, autoVal) Then
                chkAutoRefresh.Checked = autoVal
            End If
        End If
    End Sub

    Public Sub CaptureWindowLayout(layout As WindowLayoutData) Implements IManagedWindowLayout.CaptureWindowLayout
        If layout Is Nothing Then Return
        WindowLayoutStore.CaptureSplitter(layout, splitSessions, "splitSessions")
        WindowLayoutStore.CaptureGridColumns(layout, dgvActive, "dgvActive")
        WindowLayoutStore.CaptureGridColumns(layout, dgvRecent, "dgvRecent")
        If layout.ActiveFilters Is Nothing Then
            layout.ActiveFilters = New Dictionary(Of String, String)(StringComparer.Ordinal)
        End If
        layout.ActiveFilters("autoRefresh") = If(chkAutoRefresh.Checked, "true", "false")
    End Sub

    Protected Overrides Sub OnShown(e As EventArgs)
        MyBase.OnShown(e)
        ApplySplitterDistance(_restoredSplitterDistance)
        ThemeService.ApplyTheme(Me)
        ApplyDynamicTheme()

        If Not _themeSubscribed Then
            AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
            _themeSubscribed = True
        End If
        If Not _registrySubscribed Then
            AddHandler _registry.SessionsChanged, AddressOf OnRegistrySessionsChanged
            _registrySubscribed = True
        End If

        RenderSessions()
        _tmrElapsed.Enabled = True
        _tmrPoll.Enabled = chkAutoRefresh.Checked
        RequestRefresh()
    End Sub

    Protected Overrides Sub OnKeyDown(e As KeyEventArgs)
        MyBase.OnKeyDown(e)
        If e.KeyCode = Keys.F5 Then
            RequestRefresh()
            e.Handled = True
        End If
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        If _tmrElapsed IsNot Nothing Then
            _tmrElapsed.Enabled = False
            _tmrElapsed.Dispose()
            _tmrElapsed = Nothing
        End If
        If _tmrPoll IsNot Nothing Then
            _tmrPoll.Enabled = False
            _tmrPoll.Dispose()
            _tmrPoll = Nothing
        End If
        If _themeSubscribed Then
            RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
            _themeSubscribed = False
        End If
        If _registrySubscribed Then
            RemoveHandler _registry.SessionsChanged, AddressOf OnRegistrySessionsChanged
            _registrySubscribed = False
        End If
        _activeMenu?.Dispose()
        _activeMenu = Nothing
        _recentMenu?.Dispose()
        _recentMenu = Nothing
        _tipSessions?.Dispose()
        _tipSessions = Nothing
        _badgeFont?.Dispose()
        _badgeFont = Nothing
        MyBase.OnFormClosed(e)
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        ThemeService.ApplyTheme(Me)
        ApplyDynamicTheme()
        RenderSessions()
    End Sub

    Private Sub ApplyDynamicTheme()
        Dim p = ThemeService.Palette
        pnlHeader.BackColor = p.SurfaceSunken
        pnlActiveHeader.BackColor = p.SurfaceSunken
        pnlRecentHeader.BackColor = p.SurfaceSunken
        pnlSessionsToolbar.BackColor = p.SurfaceRaised
        pnlBottom.BackColor = p.SurfaceRaised
        lblSummary.ForeColor = p.TextPrimary
        lblHostMode.ForeColor = p.TextMuted
        lblActiveHeader.ForeColor = p.TextPrimary
        lblRecentHeader.ForeColor = p.TextPrimary
        ApplyActionStatusColor()
        If _activeMenu IsNot Nothing Then ThemeService.ApplyMenuTheme(_activeMenu, p)
        If _recentMenu IsNot Nothing Then ThemeService.ApplyMenuTheme(_recentMenu, p)
    End Sub

    Private Sub ApplyActionStatusColor()
        Dim p = ThemeService.Palette
        Select Case _actionTone
            Case "success"
                lblActionStatus.ForeColor = p.StatusSuccess
            Case "warning"
                lblActionStatus.ForeColor = p.StatusWarning
            Case "danger"
                lblActionStatus.ForeColor = p.StatusDanger
            Case "info"
                lblActionStatus.ForeColor = If(ThemeService.IsDark, p.StatusInfo, p.Accent)
            Case Else
                lblActionStatus.ForeColor = p.TextMuted
        End Select
    End Sub

    Private Sub SetActionStatus(message As String, tone As String)
        _actionTone = tone
        lblActionStatus.Text = If(message, "")
        ApplyActionStatusColor()
    End Sub

    Private Sub ApplySplitterDistance(desired As Integer?)
        If splitSessions Is Nothing OrElse splitSessions.IsDisposed Then Return
        Dim minP1 = splitSessions.LogicalToDeviceUnits(120)
        Dim minP2 = splitSessions.LogicalToDeviceUnits(120)
        Dim total = splitSessions.Height
        If total <= minP1 + minP2 + splitSessions.SplitterWidth Then Return
        splitSessions.Panel1MinSize = minP1
        splitSessions.Panel2MinSize = minP2
        Dim target = If(desired.HasValue AndAlso desired.Value > 0, desired.Value, total \ 2)
        target = Math.Max(minP1, Math.Min(total - minP2 - splitSessions.SplitterWidth, target))
        Try
            splitSessions.SplitterDistance = target
        Catch
        End Try
    End Sub

    Public Sub RequestRefresh()
        Dim ignoreTask = RefreshStatesAsync()
    End Sub

    Private Async Function RefreshStatesAsync() As Task
        If _isRefreshing OrElse IsDisposed Then Return
        _isRefreshing = True
        Try
            Dim repos = SafeInvoke(_reposProvider)
            Dim workers = SafeInvoke(_workersProvider)
            Dim passes = SafeInvoke(_passesProvider)

            Await Task.Run(Sub()
                               _registry.RefreshStates(repos, workers, passes, includeExternalDiscovery:=True)
                           End Sub)
            If IsDisposed Then Return
            RenderSessions()
        Catch ex As Exception
            If IsDisposed Then Return
            SetActionStatus($"Refresh failed: {ex.Message}", "warning")
        Finally
            _isRefreshing = False
        End Try
    End Function

    Private Shared Function SafeInvoke(Of T)(provider As Func(Of IEnumerable(Of T))) As List(Of T)
        If provider Is Nothing Then Return Nothing
        Try
            Dim items = provider.Invoke()
            If items Is Nothing Then Return Nothing
            Return items.ToList()
        Catch
            Return Nothing
        End Try
    End Function

    Private Sub OnRegistrySessionsChanged(sender As Object, e As EventArgs)
        If IsDisposed OrElse Not IsHandleCreated Then Return
        If InvokeRequired Then
            Try
                BeginInvoke(New Action(Sub()
                                           If Not IsDisposed Then RenderSessions()
                                       End Sub))
            Catch
            End Try
            Return
        End If
        RenderSessions()
    End Sub

    Private Sub OnElapsedTick(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        Dim nowUtc = DateTime.UtcNow
        For Each row As DataGridViewRow In dgvActive.Rows
            Dim rec = TryCast(row.Tag, SessionRecord)
            If rec Is Nothing Then Continue For
            Dim cell = row.Cells("colActElapsed")
            If cell IsNot Nothing Then
                Dim nextElapsed = SessionRegistry.FormatElapsed(rec.GetElapsed(nowUtc))
                If Not Object.Equals(cell.Value, nextElapsed) Then
                    cell.Value = nextElapsed
                End If
            End If
        Next
    End Sub

    Private Sub OnFilterChanged(sender As Object, e As EventArgs)
        If _isPopulatingFilters Then Return
        RenderSessions()
    End Sub

    Private Sub ChkAutoRefresh_CheckedChanged(sender As Object, e As EventArgs)
        If _tmrPoll IsNot Nothing Then _tmrPoll.Enabled = chkAutoRefresh.Checked
    End Sub

    Private Sub RenderSessions()
        Dim allActive = _registry.GetActiveSessions()
        Dim allRecent = _registry.GetRecentSessions()
        PopulateProjectFilter(allActive.Concat(allRecent))

        Dim projectFilter = If(cmbProjectFilter.SelectedItem IsNot Nothing, CStr(cmbProjectFilter.SelectedItem), "All projects")
        Dim search = txtSearch.Text

        _activeRecords = allActive.Where(Function(r) MatchesFilter(r, projectFilter, search)).ToList()
        _recentRecords = allRecent.Where(Function(r) MatchesFilter(r, projectFilter, search)).ToList()

        Dim isDark = ThemeService.IsDark
        Dim nowUtc = DateTime.UtcNow

        Dim sameActive = (dgvActive.Rows.Count = _activeRecords.Count)
        If sameActive Then
            For i = 0 To _activeRecords.Count - 1
                Dim existing = TryCast(dgvActive.Rows(i).Tag, SessionRecord)
                If existing Is Nothing OrElse Not String.Equals(existing.SessionId, _activeRecords(i).SessionId, StringComparison.OrdinalIgnoreCase) Then
                    sameActive = False
                    Exit For
                End If
            Next
        End If

        If sameActive Then
            For i = 0 To _activeRecords.Count - 1
                Dim rec = _activeRecords(i)
                Dim row = dgvActive.Rows(i)
                row.Tag = rec
                Dim vals As Object() = {
                    FormatStateBadgeText(rec.State),
                    rec.RepoKey,
                    FormatTicketLabel(rec),
                    SessionRuntimeMetadata.GetDisplayName(rec.Runtime),
                    If(String.IsNullOrWhiteSpace(rec.PresetName), "-", rec.PresetName),
                    SessionRegistry.FormatElapsed(rec.GetElapsed(nowUtc)),
                    FormatHostLabel(rec),
                    If(String.IsNullOrWhiteSpace(rec.StatusDetail), rec.PromptSummary, rec.StatusDetail),
                    "Pop Out"
                }
                For c = 0 To vals.Length - 1
                    If Not Object.Equals(row.Cells(c).Value, vals(c)) Then row.Cells(c).Value = vals(c)
                Next
                ApplyStateBadgeStyle(row.Cells("colActState"), rec.State, isDark)
            Next
        Else
            Dim selectedActiveId = SelectedActiveRecord()?.SessionId
            ThemeService.BeginControlUpdate(dgvActive)
            dgvActive.SuspendLayout()
            Try
                dgvActive.Rows.Clear()
                For Each rec In _activeRecords
                    Dim idx = dgvActive.Rows.Add(
                        FormatStateBadgeText(rec.State),
                        rec.RepoKey,
                        FormatTicketLabel(rec),
                        SessionRuntimeMetadata.GetDisplayName(rec.Runtime),
                        If(String.IsNullOrWhiteSpace(rec.PresetName), "-", rec.PresetName),
                        SessionRegistry.FormatElapsed(rec.GetElapsed(nowUtc)),
                        FormatHostLabel(rec),
                        If(String.IsNullOrWhiteSpace(rec.StatusDetail), rec.PromptSummary, rec.StatusDetail),
                        "Pop Out")
                    Dim row = dgvActive.Rows(idx)
                    row.Tag = rec
                    ApplyStateBadgeStyle(row.Cells("colActState"), rec.State, isDark)
                    If Not String.IsNullOrWhiteSpace(selectedActiveId) AndAlso String.Equals(rec.SessionId, selectedActiveId, StringComparison.OrdinalIgnoreCase) Then
                        row.Selected = True
                    End If
                Next
            Finally
                dgvActive.ResumeLayout()
                ThemeService.EndControlUpdate(dgvActive)
            End Try
        End If

        Dim sameRecent = (dgvRecent.Rows.Count = _recentRecords.Count)
        If sameRecent Then
            For i = 0 To _recentRecords.Count - 1
                Dim existing = TryCast(dgvRecent.Rows(i).Tag, SessionRecord)
                If existing Is Nothing OrElse Not String.Equals(existing.SessionId, _recentRecords(i).SessionId, StringComparison.OrdinalIgnoreCase) Then
                    sameRecent = False
                    Exit For
                End If
            Next
        End If

        If sameRecent Then
            For i = 0 To _recentRecords.Count - 1
                Dim rec = _recentRecords(i)
                Dim row = dgvRecent.Rows(i)
                row.Tag = rec
                Dim vals As Object() = {
                    FormatStateBadgeText(rec.State),
                    rec.RepoKey,
                    FormatTicketLabel(rec),
                    SessionRuntimeMetadata.GetDisplayName(rec.Runtime),
                    If(String.IsNullOrWhiteSpace(rec.PresetName), "-", rec.PresetName),
                    SessionRegistry.FormatElapsed(rec.GetElapsed(nowUtc)),
                    FormatLocalTime(rec.EndedAtUtc),
                    If(String.IsNullOrWhiteSpace(rec.StatusDetail), rec.PromptSummary, rec.StatusDetail),
                    "Resume"
                }
                For c = 0 To vals.Length - 1
                    If Not Object.Equals(row.Cells(c).Value, vals(c)) Then row.Cells(c).Value = vals(c)
                Next
                ApplyStateBadgeStyle(row.Cells("colRecState"), rec.State, isDark)
            Next
        Else
            Dim selectedRecentId = SelectedRecentRecord()?.SessionId
            ThemeService.BeginControlUpdate(dgvRecent)
            dgvRecent.SuspendLayout()
            Try
                dgvRecent.Rows.Clear()
                For Each rec In _recentRecords
                    Dim endedText = FormatLocalTime(rec.EndedAtUtc)
                    Dim idx = dgvRecent.Rows.Add(
                        FormatStateBadgeText(rec.State),
                        rec.RepoKey,
                        FormatTicketLabel(rec),
                        SessionRuntimeMetadata.GetDisplayName(rec.Runtime),
                        If(String.IsNullOrWhiteSpace(rec.PresetName), "-", rec.PresetName),
                        SessionRegistry.FormatElapsed(rec.GetElapsed(nowUtc)),
                        endedText,
                        If(String.IsNullOrWhiteSpace(rec.StatusDetail), rec.PromptSummary, rec.StatusDetail),
                        "Resume")
                    Dim row = dgvRecent.Rows(idx)
                    row.Tag = rec
                    ApplyStateBadgeStyle(row.Cells("colRecState"), rec.State, isDark)
                    If Not String.IsNullOrWhiteSpace(selectedRecentId) AndAlso String.Equals(rec.SessionId, selectedRecentId, StringComparison.OrdinalIgnoreCase) Then
                        row.Selected = True
                    End If
                Next
            Finally
                dgvRecent.ResumeLayout()
                ThemeService.EndControlUpdate(dgvRecent)
            End Try
        End If

        Dim waitingCount = allActive.Where(Function(r) r.State = SessionState.WaitingForInput).Count()
        Dim waitPart = If(waitingCount > 0, $", {waitingCount} waiting for input", "")
        lblSummary.Text = $"{allActive.Count} active{waitPart} | {allRecent.Count} recent"
        lblHostMode.Text = If(SessionHostRegistry.HasEmbeddedHost, "Default host: Embedded deck", "Default host: External terminal")
        lblActiveHeader.Text = $"Active Sessions ({_activeRecords.Count}) - click a row to focus"
        lblRecentHeader.Text = $"Recent Sessions ({_recentRecords.Count}) - click Resume or double-click a row"
        UpdateButtonStates()
    End Sub

    Private Sub PopulateProjectFilter(records As IEnumerable(Of SessionRecord))
        Dim current = If(cmbProjectFilter.SelectedItem IsNot Nothing, CStr(cmbProjectFilter.SelectedItem), "All projects")
        Dim keys As New SortedSet(Of String)(StringComparer.OrdinalIgnoreCase)
        If records IsNot Nothing Then
            For Each r In records
                If r IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(r.RepoKey) Then
                    keys.Add(r.RepoKey.Trim())
                End If
            Next
        End If

        Dim desired As New List(Of String) From {"All projects"}
        desired.AddRange(keys)
        If cmbProjectFilter.Items.Count = desired.Count Then
            Dim same = True
            For i = 0 To desired.Count - 1
                If Not String.Equals(CStr(cmbProjectFilter.Items(i)), desired(i), StringComparison.OrdinalIgnoreCase) Then
                    same = False
                    Exit For
                End If
            Next
            If same Then Return
        End If

        _isPopulatingFilters = True
        Try
            cmbProjectFilter.Items.Clear()
            For Each item In desired
                cmbProjectFilter.Items.Add(item)
            Next
            Dim restoreIdx = desired.FindIndex(Function(k) String.Equals(k, current, StringComparison.OrdinalIgnoreCase))
            cmbProjectFilter.SelectedIndex = If(restoreIdx >= 0, restoreIdx, 0)
        Finally
            _isPopulatingFilters = False
        End Try
    End Sub

    Private Sub ApplyStateBadgeStyle(cell As DataGridViewCell, state As SessionState, isDark As Boolean)
        If cell Is Nothing Then Return
        Dim colors = GetStateBadgeColors(state, isDark)
        cell.Style.BackColor = colors.BackColor
        cell.Style.ForeColor = colors.ForeColor
        cell.Style.SelectionBackColor = colors.BackColor
        cell.Style.SelectionForeColor = colors.ForeColor
        cell.Style.Alignment = DataGridViewContentAlignment.MiddleCenter
        If _badgeFont IsNot Nothing Then
            cell.Style.Font = _badgeFont
        End If
    End Sub

    Private Shared Function FormatLocalTime(utcIso As String) As String
        If String.IsNullOrWhiteSpace(utcIso) Then Return "-"
        Dim parsed As DateTimeOffset
        If DateTimeOffset.TryParse(utcIso, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal Or DateTimeStyles.AdjustToUniversal, parsed) Then
            Return parsed.ToLocalTime().ToString("MM-dd HH:mm", CultureInfo.InvariantCulture)
        End If
        Return "-"
    End Function

    Private Function SelectedActiveRecord() As SessionRecord
        If dgvActive.SelectedRows.Count = 0 Then Return Nothing
        Return TryCast(dgvActive.SelectedRows(0).Tag, SessionRecord)
    End Function

    Private Function SelectedRecentRecord() As SessionRecord
        If dgvRecent.SelectedRows.Count = 0 Then Return Nothing
        Return TryCast(dgvRecent.SelectedRows(0).Tag, SessionRecord)
    End Function

    Private Sub UpdateButtonStates()
        Dim act = SelectedActiveRecord()
        Dim rec = SelectedRecentRecord()
        btnFocus.Enabled = (act IsNot Nothing)
        btnPopOut.Enabled = (act IsNot Nothing)
        btnTerminate.Enabled = (act IsNot Nothing AndAlso act.IsActive)
        btnResume.Enabled = (rec IsNot Nothing AndAlso rec.CanResume)
        btnClearHistory.Enabled = (_registry.GetRecentSessions().Count > 0)
    End Sub

    Private Sub DgvActive_CellClick(sender As Object, e As DataGridViewCellEventArgs)
        If e.RowIndex < 0 OrElse e.ColumnIndex < 0 Then Return
        Dim rec = TryCast(dgvActive.Rows(e.RowIndex).Tag, SessionRecord)
        If rec Is Nothing Then Return
        Dim colName = dgvActive.Columns(e.ColumnIndex).Name
        If String.Equals(colName, "colActPopOut", StringComparison.Ordinal) Then
            PopOutActiveRecord(rec)
        Else
            FocusActiveRecord(rec)
        End If
    End Sub

    Private Sub DgvActive_CellMouseUp(sender As Object, e As DataGridViewCellMouseEventArgs)
        If e.Button <> MouseButtons.Right OrElse e.RowIndex < 0 Then Return
        dgvActive.ClearSelection()
        dgvActive.Rows(e.RowIndex).Selected = True
        dgvActive.CurrentCell = dgvActive.Rows(e.RowIndex).Cells(Math.Max(0, e.ColumnIndex))
        Dim rec = TryCast(dgvActive.Rows(e.RowIndex).Tag, SessionRecord)
        If rec Is Nothing Then Return
        ShowActiveContextMenu(rec, Cursor.Position)
    End Sub

    Private Sub ShowActiveContextMenu(rec As SessionRecord, screenPoint As Point)
        _activeMenu?.Dispose()
        Dim menu As New ContextMenuStrip() With {.ShowImageMargin = False}

        Dim mFocus As New ToolStripMenuItem("Focus Session")
        AddHandler mFocus.Click, Sub() FocusActiveRecord(rec)

        Dim mPopOut As New ToolStripMenuItem("Pop Out to External Terminal")
        AddHandler mPopOut.Click, Sub() PopOutActiveRecord(rec)

        Dim mSpec As New ToolStripMenuItem("Open Ticket Spec") With {
            .Enabled = (_openTicketSpec IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(rec.RepoKey) AndAlso Not String.IsNullOrWhiteSpace(rec.TicketId))
        }
        AddHandler mSpec.Click, Sub() _openTicketSpec?.Invoke(rec.RepoKey, rec.TicketId)

        Dim mStop As New ToolStripMenuItem("Stop Session") With {.Enabled = rec.IsActive}
        AddHandler mStop.Click, Sub() TerminateActiveRecord(rec)

        menu.Items.AddRange({mFocus, mPopOut, mSpec, New ToolStripSeparator(), mStop})
        ThemeService.ApplyMenuTheme(menu, ThemeService.Palette)
        _activeMenu = menu
        menu.Show(screenPoint)
    End Sub

    Private Sub DgvRecent_CellClick(sender As Object, e As DataGridViewCellEventArgs)
        If e.RowIndex < 0 OrElse e.ColumnIndex < 0 Then Return
        Dim rec = TryCast(dgvRecent.Rows(e.RowIndex).Tag, SessionRecord)
        If rec Is Nothing Then Return
        If String.Equals(dgvRecent.Columns(e.ColumnIndex).Name, "colRecResume", StringComparison.Ordinal) Then
            ResumeRecentRecord(rec)
        End If
    End Sub

    Private Sub DgvRecent_CellDoubleClick(sender As Object, e As DataGridViewCellEventArgs)
        If e.RowIndex < 0 Then Return
        Dim rec = TryCast(dgvRecent.Rows(e.RowIndex).Tag, SessionRecord)
        If rec Is Nothing Then Return
        ResumeRecentRecord(rec)
    End Sub

    Private Sub DgvRecent_CellMouseUp(sender As Object, e As DataGridViewCellMouseEventArgs)
        If e.Button <> MouseButtons.Right OrElse e.RowIndex < 0 Then Return
        dgvRecent.ClearSelection()
        dgvRecent.Rows(e.RowIndex).Selected = True
        dgvRecent.CurrentCell = dgvRecent.Rows(e.RowIndex).Cells(Math.Max(0, e.ColumnIndex))
        Dim rec = TryCast(dgvRecent.Rows(e.RowIndex).Tag, SessionRecord)
        If rec Is Nothing Then Return
        ShowRecentContextMenu(rec, Cursor.Position)
    End Sub

    Private Sub ShowRecentContextMenu(rec As SessionRecord, screenPoint As Point)
        _recentMenu?.Dispose()
        Dim menu As New ContextMenuStrip() With {.ShowImageMargin = False}

        Dim mResume As New ToolStripMenuItem("Resume Session") With {.Enabled = rec.CanResume}
        AddHandler mResume.Click, Sub() ResumeRecentRecord(rec)

        Dim mResumeExt As New ToolStripMenuItem("Resume in External Terminal") With {.Enabled = rec.CanResume}
        AddHandler mResumeExt.Click, Sub() ResumeRecentRecord(rec, preferExternal:=True)

        Dim mSpec As New ToolStripMenuItem("Open Ticket Spec") With {
            .Enabled = (_openTicketSpec IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(rec.RepoKey) AndAlso Not String.IsNullOrWhiteSpace(rec.TicketId))
        }
        AddHandler mSpec.Click, Sub() _openTicketSpec?.Invoke(rec.RepoKey, rec.TicketId)

        menu.Items.AddRange({mResume, mResumeExt, New ToolStripSeparator(), mSpec})
        ThemeService.ApplyMenuTheme(menu, ThemeService.Palette)
        _recentMenu = menu
        menu.Show(screenPoint)
    End Sub

    Private Sub FocusActiveRecord(rec As SessionRecord)
        If rec Is Nothing Then Return
        Dim ok = _registry.FocusSession(rec)
        If ok Then
            SetActionStatus($"Focused {SessionRuntimeMetadata.GetDisplayName(rec.Runtime)} session ({rec.SessionId}).", "info")
        Else
            SetActionStatus($"Could not focus session '{rec.SessionId}' - its window may have closed.", "warning")
        End If
    End Sub

    Private Sub PopOutActiveRecord(rec As SessionRecord)
        If rec Is Nothing Then Return
        Dim res = _registry.PopOutSession(rec.SessionId)
        If res IsNot Nothing AndAlso res.Success Then
            SetActionStatus($"Popped out session '{rec.SessionId}' to an external terminal.", "success")
            _logMessage?.Invoke($"Popped out session '{rec.SessionId}' to an external terminal.")
            RenderSessions()
        Else
            Dim msg = If(res IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(res.ErrorMessage), res.ErrorMessage, "Could not pop out session.")
            SetActionStatus(msg, "warning")
        End If
    End Sub

    Private Sub TerminateActiveRecord(rec As SessionRecord)
        If rec Is Nothing OrElse Not rec.IsActive Then Return
        Dim target = If(String.IsNullOrWhiteSpace(rec.TicketId), rec.RepoKey, $"{rec.RepoKey}:{rec.TicketId}")
        Dim answer = MessageBox.Show(
            Me,
            $"Stop active {SessionRuntimeMetadata.GetDisplayName(rec.Runtime)} session for {target}?",
            "Stop Session",
            MessageBoxButtons.YesNo,
            MessageBoxIcon.Question,
            MessageBoxDefaultButton.Button2)
        If answer <> DialogResult.Yes Then Return

        If _registry.TerminateSession(rec.SessionId) Then
            SetActionStatus($"Stopped session '{rec.SessionId}'.", "info")
            _logMessage?.Invoke($"Stopped session '{rec.SessionId}'.")
            RenderSessions()
        Else
            SetActionStatus($"Could not stop session '{rec.SessionId}' - it may have already exited.", "warning")
        End If
    End Sub

    Private Sub ResumeRecentRecord(rec As SessionRecord, Optional preferExternal As Boolean = False)
        If rec Is Nothing Then Return
        If Not rec.CanResume Then
            SetActionStatus($"Session '{rec.SessionId}' has no resume metadata.", "warning")
            Return
        End If

        Dim outcome = SessionLauncher.ResumeRecord(
            rec,
            preferExternal:=preferExternal,
            registry:=_registry,
            yieldController:=_yieldController,
            logMessage:=_logMessage)
        If outcome.Launched Then
            SetActionStatus($"Resumed {SessionRuntimeMetadata.GetDisplayName(rec.Runtime)} session ({outcome.Record?.SessionId}).", "success")
            RenderSessions()
        Else
            SetActionStatus(If(String.IsNullOrWhiteSpace(outcome.ErrorMessage), "Could not resume session.", outcome.ErrorMessage), "danger")
        End If
    End Sub

    Private Sub BtnClearHistory_Click(sender As Object, e As EventArgs)
        If _registry.GetRecentSessions().Count = 0 Then Return
        Dim answer = MessageBox.Show(
            Me,
            "Clear all entries from Recent Sessions history?",
            "Clear Recent Sessions",
            MessageBoxButtons.YesNo,
            MessageBoxIcon.Question,
            MessageBoxDefaultButton.Button2)
        If answer <> DialogResult.Yes Then Return
        _registry.ClearRecentHistory()
        SetActionStatus("Cleared Recent Sessions history.", "info")
        RenderSessions()
    End Sub
End Class
