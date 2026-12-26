Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Linq

''' <summary>
''' Host callbacks allowing FormProjectWorkspace to delegate spec opening, raw queue editing,
''' portfolio refreshes, and console logging to MainForm.
''' </summary>
Public Class ProjectWorkspaceHostCallbacks
    Public Property OpenTicketSpec As Action(Of String, String) = Nothing
    Public Property OpenRawQueueFile As Action(Of RepoInfo) = Nothing
    Public Property OpenNewSpec As Action(Of String) = Nothing
    Public Property OpenBuildLauncher As Action(Of String) = Nothing
    Public Property NotifyPortfolioMutation As Action(Of String) = Nothing
    Public Property RequestPortfolioRefresh As Action = Nothing
    Public Property LogMessage As Action(Of String) = Nothing
End Class

''' <summary>
''' Modeless, resizable per-project workspace window showing a slim snapshot header and a
''' collapsible release-package private queue backed by ProjectWorkspaceState and ProjectQueueWatcher.
''' </summary>
Public Partial Class FormProjectWorkspace
    Inherits Form
    Implements IManagedWindowLayout

    Public Const WorkspaceWindowKind As String = WindowManager.KindProjectWorkspace

    Private Const GridLayoutKey As String = "dgvQueue"
    Private Const DrawerSplitterKey As String = "drawer"
    Private Const GroupOverridesFilterKey As String = "groupOverrides"

    ' WCAG AA (>= 4.5:1) badge and group-header palettes verified in both Light and Dark themes.
    Friend Shared ReadOnly BadgeGreenLightBack As Color = Color.FromArgb(218, 251, 225)
    Friend Shared ReadOnly BadgeGreenLightFore As Color = Color.FromArgb(17, 99, 41)
    Friend Shared ReadOnly BadgeGreenDarkBack As Color = Color.FromArgb(18, 56, 30)
    Friend Shared ReadOnly BadgeGreenDarkFore As Color = Color.FromArgb(110, 224, 138)

    Friend Shared ReadOnly BadgeDangerLightBack As Color = Color.FromArgb(255, 235, 233)
    Friend Shared ReadOnly BadgeDangerLightFore As Color = Color.FromArgb(164, 14, 38)
    Friend Shared ReadOnly BadgeDangerDarkBack As Color = Color.FromArgb(78, 24, 28)
    Friend Shared ReadOnly BadgeDangerDarkFore As Color = Color.FromArgb(255, 148, 146)

    Friend Shared ReadOnly BadgeInfoLightBack As Color = Color.FromArgb(221, 244, 255)
    Friend Shared ReadOnly BadgeInfoLightFore As Color = Color.FromArgb(5, 80, 174)
    Friend Shared ReadOnly BadgeInfoDarkBack As Color = Color.FromArgb(20, 48, 84)
    Friend Shared ReadOnly BadgeInfoDarkFore As Color = Color.FromArgb(121, 192, 255)

    Friend Shared ReadOnly BadgeNeutralLightBack As Color = Color.FromArgb(234, 238, 242)
    Friend Shared ReadOnly BadgeNeutralLightFore As Color = Color.FromArgb(66, 74, 83)
    Friend Shared ReadOnly BadgeNeutralDarkBack As Color = Color.FromArgb(43, 49, 57)
    Friend Shared ReadOnly BadgeNeutralDarkFore As Color = Color.FromArgb(190, 200, 212)

    Friend Shared ReadOnly GroupHeaderLightBack As Color = Color.FromArgb(234, 239, 245)
    Friend Shared ReadOnly GroupHeaderLightFore As Color = Color.FromArgb(27, 31, 36)
    Friend Shared ReadOnly GroupHeaderDarkBack As Color = Color.FromArgb(33, 39, 48)
    Friend Shared ReadOnly GroupHeaderDarkFore As Color = Color.FromArgb(240, 246, 252)

    Private Enum QueueGridRowKind
        PackageHeader = 0
        TicketRow = 1
    End Enum

    Private NotInheritable Class QueueGridRowEntry
        Public Property Kind As QueueGridRowKind = QueueGridRowKind.TicketRow
        Public Property PackageKey As String = ""
        Public Property Group As ProjectPackageGroup = Nothing
        Public Property Ticket As ProjectTicketRow = Nothing
        Public Property RowKey As String = ""
    End Class

    Private Structure GridViewState
        Public FirstRow As Integer
        Public HorizOffset As Integer
        Public SelectedKey As String
    End Structure

    Private ReadOnly _repoKey As String
    Private ReadOnly _callbacks As ProjectWorkspaceHostCallbacks
    Private ReadOnly _groupExpandedOverrides As New Dictionary(Of String, Boolean)(StringComparer.Ordinal)
    Private ReadOnly _persistedFilters As New Dictionary(Of String, String)(StringComparer.Ordinal)

    Private _repo As RepoInfo
    Private _allRepos As IReadOnlyList(Of RepoInfo) = Array.Empty(Of RepoInfo)()
    Private _queueSnapshot As QueueSnapshot = Nothing
    Private _walkSnapshot As WalkSnapshot = Nothing
    Private _releasesSnapshot As ReleasesSnapshot = Nothing
    Private _stopInfo As StopInfo = Nothing
    Private _workers As IReadOnlyList(Of WorkerInfo) = Array.Empty(Of WorkerInfo)()

    Private _lastSnapshot As ProjectWorkspaceSnapshot = Nothing
    Private _watcher As ProjectQueueWatcher = Nothing
    Private _isLoadingSnapshot As Boolean = False
    Private _pendingReload As Boolean = False
    Private _pendingForceReload As Boolean = False
    Private _isRenderingGrid As Boolean = False
    Private _lastContextStamp As String = ""
    Private _lastLoadedContextStamp As String = ""
    Private _lastPortfolioSig As String = ""
    Private _lastRepoWorkersSig As String = ""
    Private _lastQueueGridRenderSig As String = ""

    ' Extension points reserved for CANONR-0974 (filters/recovery) and CANONR-0979 (collapsible drawer).
    Protected _drawerSplitter As SplitContainer = Nothing
    Protected pnlSnapshotHeader As FlowLayoutPanel
    Protected lblStatusBadge As Label
    Protected lblReleasePrepBadge As Label
    Protected lblLastBuildBadge As Label
    Protected pnlStoreBadges As FlowLayoutPanel
    Protected lblNightlyBadge As Label
    Protected lblClosedSinceBuild As Label
    Protected btnRefresh As Button
    Protected lblSubSummary As Label
    Protected pnlQueueNotice As Panel
    Protected lblQueueNotice As Label
    Protected pnlContentHost As Panel
    Protected dgvQueue As DataGridView

    Private _tip As ToolTip
    Private _boldFont As Font = Nothing
    Private _headerFont As Font = Nothing
    Private _badgeFont As Font = Nothing

    Public ReadOnly Property RepoKey As String
        Get
            Return _repoKey
        End Get
    End Property

    Public ReadOnly Property CurrentRepo As RepoInfo
        Get
            Return _repo
        End Get
    End Property

    Public ReadOnly Property LastSnapshot As ProjectWorkspaceSnapshot
        Get
            Return _lastSnapshot
        End Get
    End Property

    Public Sub New(repo As RepoInfo, Optional callbacks As ProjectWorkspaceHostCallbacks = Nothing)
        If repo Is Nothing Then Throw New ArgumentNullException(NameOf(repo))
        _repo = repo
        _repoKey = If(repo.Key, "").Trim()
        _callbacks = If(callbacks, New ProjectWorkspaceHostCallbacks())

        InitializeComponent()
        ConfigureQueueColumns()
        Me.Text = FormatWindowTitle(_repoKey, repo.CurrentRelease)
    End Sub

    ' ---- Pure formatting & state helpers ----

    Public Shared Function FormatWindowTitle(repoKey As String, currentRelease As String) As String
        Dim key = If(repoKey, "").Trim()
        Dim rel = If(currentRelease, "").Trim()
        If rel.Length > 0 Then
            Return $"{key} - Release {rel} | PQShell"
        End If
        Return $"{key} | PQShell"
    End Function

    Public Shared Function IsGroupExpanded(group As ProjectPackageGroup, groupOverrides As IDictionary(Of String, Boolean)) As Boolean
        If group Is Nothing Then Return False
        Dim saved As Boolean
        If groupOverrides IsNot Nothing AndAlso groupOverrides.TryGetValue(group.PackageKey, saved) Then
            Return saved
        End If
        Return group.DefaultExpanded
    End Function

    Public Shared Function FormatPackageHeaderText(group As ProjectPackageGroup, expanded As Boolean) As String
        If group Is Nothing Then Return ""
        Dim prefix = If(expanded, "▼ ", "▶ ")
        If group.IsUnscheduled Then
            Return $"{prefix}-- Unscheduled"
        End If
        Return $"{prefix}Release {group.PackageKey}"
    End Function

    Public Shared Function FormatPackageHeaderSummary(group As ProjectPackageGroup, expanded As Boolean) As String
        If group Is Nothing Then Return ""
        Dim parts As New List(Of String)()
        If group.IsCurrentRelease Then parts.Add("current next release")

        Dim count = group.Tickets.Count
        parts.Add(If(count = 1, "1 ticket", $"{count.ToString(CultureInfo.InvariantCulture)} tickets"))

        Dim activeCount = Enumerable.Count(group.Tickets, Function(t) t.IsTaken OrElse String.Equals(t.Status, "In Progress", StringComparison.OrdinalIgnoreCase))
        If activeCount > 0 Then parts.Add($"{activeCount.ToString(CultureInfo.InvariantCulture)} active")

        Dim pinnedCount = Enumerable.Count(group.Tickets, Function(t) t.IsPinned)
        If pinnedCount > 0 Then parts.Add($"{pinnedCount.ToString(CultureInfo.InvariantCulture)} pinned")

        If Not expanded Then parts.Add("click to expand")
        Return String.Join("  |  ", parts)
    End Function

    Public Shared Function FormatIdleWarningText(row As ProjectTicketRow) As String
        If row Is Nothing OrElse Not row.IsIdle Then Return ""
        If row.IdleCount > 0 Then
            Return $"⚠ Idle ({row.IdleCount.ToString(CultureInfo.InvariantCulture)})"
        End If
        Return "⚠ Idle"
    End Function

    Public Shared Function FormatGlobalPositionText(row As ProjectTicketRow) As String
        If row IsNot Nothing AndAlso row.GlobalQueuePosition.HasValue Then
            Return "#" & row.GlobalQueuePosition.Value.ToString(CultureInfo.InvariantCulture)
        End If
        Return "-"
    End Function

    ' ---- Layout construction ----

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(1060, 640)
        Me.MinimumSize = New Size(680, 440)
        Me.FormBorderStyle = FormBorderStyle.Sizable
        Me.MaximizeBox = True
        Me.MinimizeBox = True
        Me.ShowInTaskbar = True
        Me.StartPosition = FormStartPosition.CenterScreen
        Me.KeyPreview = True
        Me.Font = New Font("Segoe UI", 9.0F)

        _tip = New ToolTip()

        pnlSnapshotHeader = New FlowLayoutPanel With {
            .Name = "pnlSnapshotHeader",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .WrapContents = True,
            .Padding = New Padding(8, 6, 8, 6)
        }

        lblStatusBadge = CreateBadgeLabel("lblStatusBadge", "Loading..")
        lblReleasePrepBadge = CreateBadgeLabel("lblReleasePrepBadge", "")
        lblReleasePrepBadge.Visible = False
        lblLastBuildBadge = CreateBadgeLabel("lblLastBuildBadge", "No build")

        pnlStoreBadges = New FlowLayoutPanel With {
            .Name = "pnlStoreBadges",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .WrapContents = True,
            .Margin = New Padding(0),
            .Padding = New Padding(0),
            .Visible = False
        }

        lblNightlyBadge = CreateBadgeLabel("lblNightlyBadge", "○ Nightly")
        lblClosedSinceBuild = CreateBadgeLabel("lblClosedSinceBuild", "No build recorded")

        btnRefresh = New Button With {
            .Name = "btnRefresh",
            .Text = "↻ &Refresh",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(84, 26),
            .Padding = New Padding(6, 0, 6, 0),
            .Margin = New Padding(6, 1, 8, 1),
            .AccessibleName = "Refresh project workspace",
            .AccessibleRole = AccessibleRole.PushButton
        }
        _tip.SetToolTip(btnRefresh, "Reloads this project's private queue and requests a portfolio refresh (F5)")
        AddHandler btnRefresh.Click, AddressOf OnRefreshClick

        lblSubSummary = New Label With {
            .Name = "lblSubSummary",
            .Text = "Loading workspace..",
            .AutoSize = True,
            .UseMnemonic = False,
            .Margin = New Padding(2, 6, 4, 2),
            .AccessibleName = "Project workspace summary"
        }

        pnlSnapshotHeader.Controls.AddRange({
            lblStatusBadge,
            lblReleasePrepBadge,
            lblLastBuildBadge,
            pnlStoreBadges,
            lblNightlyBadge,
            lblClosedSinceBuild,
            btnRefresh,
            lblSubSummary
        })

        pnlQueueNotice = New Panel With {
            .Name = "pnlQueueNotice",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .Visible = False,
            .Padding = New Padding(10, 5, 10, 5)
        }

        lblQueueNotice = New Label With {
            .Name = "lblQueueNotice",
            .AutoSize = True,
            .UseMnemonic = False,
            .Dock = DockStyle.Fill,
            .AccessibleName = "Queue warning notice"
        }
        pnlQueueNotice.Controls.Add(lblQueueNotice)

        pnlContentHost = New Panel With {
            .Name = "pnlContentHost",
            .Dock = DockStyle.Fill
        }

        dgvQueue = New DataGridView With {
            .Name = "dgvQueue",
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
            .AccessibleName = "Project private ticket queue"
        }
        ThemeService.EnableDoubleBuffering(dgvQueue)

        AddHandler dgvQueue.CellClick, AddressOf OnQueueCellClick
        AddHandler dgvQueue.CellDoubleClick, AddressOf OnQueueCellDoubleClick
        AddHandler dgvQueue.KeyDown, AddressOf OnQueueKeyDown

        InitializeFilterAndRecoveryUi()
        InitializeSteeringUi()
        InitializeDrawerUi()

        pnlSnapshotHeader.Controls.Add(btnToggleDrawer)
        pnlSnapshotHeader.Controls.SetChildIndex(btnToggleDrawer, pnlSnapshotHeader.Controls.IndexOf(btnRefresh) + 1)

        _drawerSplitter.Panel1.Controls.Add(dgvQueue)
        _drawerSplitter.Panel1.Controls.Add(pnlEmptyState)
        pnlContentHost.Controls.Add(_drawerSplitter)

        ' Reverse dock order so Top panels sit cleanly above Fill content host.
        Me.Controls.Add(pnlContentHost)
        Me.Controls.Add(pnlQueueNotice)
        Me.Controls.Add(pnlRankNotice)
        Me.Controls.Add(pnlRecoveryBanner)
        Me.Controls.Add(pnlSteeringBar)
        Me.Controls.Add(pnlFilterBar)
        Me.Controls.Add(pnlSnapshotHeader)

        Me.ResumeLayout(False)
        Me.PerformLayout()
    End Sub

    Private Shared Function CreateBadgeLabel(name As String, text As String) As Label
        Return New Label With {
            .Name = name,
            .Text = text,
            .AutoSize = True,
            .UseMnemonic = False,
            .Padding = New Padding(7, 3, 7, 3),
            .Margin = New Padding(0, 2, 6, 2),
            .TextAlign = ContentAlignment.MiddleLeft
        }
    End Function

    Private Sub ConfigureQueueColumns()
        dgvQueue.Columns.Clear()
        AddTextColumn("colTicketId", "Ticket", 135, 90, "Ticket ID (📌 pinned, ▶ active worker) or release package heading")
        AddTextColumn("colTitle", "Title", 280, 180, "Short ticket title or release package summary")
        AddTextColumn("colStatus", "Status", 115, 72, "Current catalog status of the ticket")
        AddTextColumn("colComplexity", "Grade", 62, 44, "Complexity grade (0-100)")
        AddTextColumn("colAge", "Age", 54, 40, "Time since the ticket was last updated")
        AddTextColumn("colIdle", "Idle", 84, 56, "Idle-hold warning when repeated passes made no progress")
        AddTextColumn("colBlockers", "Blockers", 125, 70, "Blocker ticket links waiting to finish first")
        AddTextColumn("colGlobalPos", "Global #", 66, 50, "1-based position in the global portfolio queue")

        Dim titleCol = dgvQueue.Columns("colTitle")
        If titleCol IsNot Nothing Then
            titleCol.AutoSizeMode = DataGridViewAutoSizeColumnMode.Fill
        End If
    End Sub

    Private Sub AddTextColumn(name As String, header As String, width As Integer, minWidth As Integer, headerTip As String)
        dgvQueue.Columns.Add(name, header)
        Dim col = dgvQueue.Columns(name)
        col.Width = dgvQueue.LogicalToDeviceUnits(width)
        col.MinimumWidth = dgvQueue.LogicalToDeviceUnits(minWidth)
        col.SortMode = DataGridViewColumnSortMode.NotSortable
        If headerTip <> "" Then col.ToolTipText = headerTip
    End Sub

    ' ---- Window lifecycle & persistence ----

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)
        _boldFont = New Font(dgvQueue.Font, FontStyle.Bold)
        _headerFont = New Font(dgvQueue.Font, FontStyle.Bold)
        _badgeFont = New Font(Me.Font, FontStyle.Bold)

        lblStatusBadge.Font = _badgeFont
        lblNightlyBadge.Font = _badgeFont
        InitializeFilterAndRecoveryFonts()

        If Not WindowManager.TryRestoreWindowLayout(Me, WorkspaceWindowKind, _repoKey) Then
            UiState.ApplyWindowBoundsSafely(Me, Nothing)
        End If
        SyncFilterControlsFromState()
        InitializeSteeringLifecycle()
        InitializeDrawerFonts()
        InitializeDrawerLifecycle()

        StartWatcher()
        RefreshWorkspaceAsync(force:=True)
    End Sub

    Protected Overrides Sub OnShown(e As EventArgs)
        MyBase.OnShown(e)
        ThemeService.ApplyTheme(Me)
        ApplyCustomTheme()
        OnDrawerShown()
        AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
    End Sub

    Protected Overrides Sub OnKeyDown(e As KeyEventArgs)
        MyBase.OnKeyDown(e)
        If e.KeyCode = Keys.F5 Then
            RefreshWorkspaceAsync(force:=True)
            _callbacks.RequestPortfolioRefresh?.Invoke()
            e.Handled = True
        ElseIf e.Control AndAlso e.KeyCode = Keys.D Then
            ToggleDrawerExpanded()
            e.Handled = True
            e.SuppressKeyPress = True
        ElseIf e.Control AndAlso e.KeyCode = Keys.F Then
            FocusSearchBox()
            e.Handled = True
            e.SuppressKeyPress = True
        ElseIf e.KeyCode = Keys.Escape AndAlso txtSearch IsNot Nothing AndAlso txtSearch.Focused AndAlso txtSearch.TextLength > 0 Then
            txtSearch.Clear()
            e.Handled = True
            e.SuppressKeyPress = True
        End If
    End Sub

    Public Sub ApplyWindowLayout(layout As WindowLayoutData) Implements IManagedWindowLayout.ApplyWindowLayout
        If layout Is Nothing Then Return
        WindowLayoutStore.ApplyGridColumns(layout, dgvQueue, GridLayoutKey, 28)
        If _drawerSplitter IsNot Nothing Then
            WindowLayoutStore.ApplySplitter(layout, _drawerSplitter, DrawerSplitterKey)
        End If

        _persistedFilters.Clear()
        If layout.ActiveFilters IsNot Nothing Then
            For Each kv As KeyValuePair(Of String, String) In layout.ActiveFilters
                If Not String.IsNullOrWhiteSpace(kv.Key) Then
                    _persistedFilters(kv.Key.Trim()) = If(kv.Value, "")
                End If
            Next
        End If

        _groupExpandedOverrides.Clear()
        Dim rawOverrides As String = ""
        If _persistedFilters.TryGetValue(GroupOverridesFilterKey, rawOverrides) AndAlso Not String.IsNullOrWhiteSpace(rawOverrides) Then
            For Each item In rawOverrides.Split(";"c, StringSplitOptions.RemoveEmptyEntries)
                Dim eq = item.IndexOf("="c)
                If eq <= 0 OrElse eq >= item.Length - 1 Then Continue For
                Dim pkgKey = item.Substring(0, eq).Trim()
                Dim flagText = item.Substring(eq + 1).Trim()
                If pkgKey.Length = 0 Then Continue For
                If flagText = "1" OrElse String.Equals(flagText, "true", StringComparison.OrdinalIgnoreCase) Then
                    _groupExpandedOverrides(pkgKey) = True
                ElseIf flagText = "0" OrElse String.Equals(flagText, "false", StringComparison.OrdinalIgnoreCase) Then
                    _groupExpandedOverrides(pkgKey) = False
                End If
            Next
        End If

        RestoreFilterStateFromPersisted()
        RestoreDrawerStateFromPersisted(layout)
    End Sub

    Public Sub CaptureWindowLayout(layout As WindowLayoutData) Implements IManagedWindowLayout.CaptureWindowLayout
        If layout Is Nothing Then Return
        WindowLayoutStore.CaptureGridColumns(layout, dgvQueue, GridLayoutKey)
        WindowLayoutStore.CaptureSortState(layout, dgvQueue)
        If _drawerSplitter IsNot Nothing Then
            WindowLayoutStore.CaptureSplitter(layout, _drawerSplitter, DrawerSplitterKey)
        End If

        SaveFilterStateToPersisted()
        SaveDrawerStateToPersisted(layout)

        If layout.ActiveFilters Is Nothing Then
            layout.ActiveFilters = New Dictionary(Of String, String)(StringComparer.Ordinal)
        End If
        For Each kv As KeyValuePair(Of String, String) In _persistedFilters
            If Not String.IsNullOrWhiteSpace(kv.Key) Then
                layout.ActiveFilters(kv.Key) = If(kv.Value, "")
            End If
        Next

        If _groupExpandedOverrides.Count > 0 Then
            Dim serialized = String.Join(";", _groupExpandedOverrides.OrderBy(Function(kv) kv.Key, StringComparer.Ordinal).Select(Function(kv) $"{kv.Key}={If(kv.Value, "1", "0")}"))
            layout.ActiveFilters(GroupOverridesFilterKey) = serialized
        Else
            layout.ActiveFilters.Remove(GroupOverridesFilterKey)
        End If
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        ThemeService.ApplyTheme(Me)
        ApplyCustomTheme()
        If _lastSnapshot IsNot Nothing Then
            RenderSnapshot(_lastSnapshot)
        End If
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
        StopAndDisposeWatcher()
        DisposeDrawerResources()
        DisposeSteeringResources()
        DisposeFiltersAndRecoveryResources()
        ClearStoreBadges()
        _boldFont?.Dispose() : _boldFont = Nothing
        _headerFont?.Dispose() : _headerFont = Nothing
        _badgeFont?.Dispose() : _badgeFont = Nothing
        _tip?.Dispose() : _tip = Nothing
        MyBase.OnFormClosed(e)
    End Sub

    ' ---- Watcher & live updates ----

    Private Sub StartWatcher()
        StopAndDisposeWatcher()
        Try
            _watcher = New ProjectQueueWatcher(_repo) With {.MarshalTarget = Me}
            AddHandler _watcher.Changed, AddressOf OnWatcherChanged
            _watcher.Start()
        Catch ex As Exception
            _callbacks.LogMessage?.Invoke($"Project workspace watcher for '{_repoKey}' failed to start: {ex.Message}")
        End Try
    End Sub

    Private Sub StopAndDisposeWatcher()
        If _watcher Is Nothing Then Return
        RemoveHandler _watcher.Changed, AddressOf OnWatcherChanged
        _watcher.Dispose()
        _watcher = Nothing
    End Sub

    Private Sub OnWatcherChanged(sender As Object, e As ProjectQueueChangedEventArgs)
        If IsDisposed Then Return
        RefreshWorkspaceAsync(force:=True)
        If e IsNot Nothing AndAlso e.PortfolioChanged Then
            RefreshDrawerSessionsAsync()
        End If
    End Sub

    Private Sub OnRefreshClick(sender As Object, e As EventArgs)
        RefreshWorkspaceAsync(force:=True)
        _callbacks.RequestPortfolioRefresh?.Invoke()
    End Sub

    Public Sub ApplyPortfolioContext(
        repo As RepoInfo,
        allRepos As IReadOnlyList(Of RepoInfo),
        queueSnapshot As QueueSnapshot,
        walkSnapshot As WalkSnapshot,
        releasesSnapshot As ReleasesSnapshot,
        stopInfo As StopInfo,
        Optional workers As IReadOnlyList(Of WorkerInfo) = Nothing)

        If IsDisposed Then Return
        If repo IsNot Nothing Then _repo = repo
        If allRepos IsNot Nothing Then _allRepos = allRepos.ToList()
        If queueSnapshot IsNot Nothing Then _queueSnapshot = queueSnapshot
        If walkSnapshot IsNot Nothing Then _walkSnapshot = walkSnapshot
        If releasesSnapshot IsNot Nothing Then _releasesSnapshot = releasesSnapshot
        If stopInfo IsNot Nothing Then _stopInfo = stopInfo

        Dim workersChanged = False
        If workers IsNot Nothing Then
            Dim nextWorkers = workers.ToList()
            Dim nextWorkersSig = BuildRepoWorkersSignature(_repoKey, nextWorkers)
            _workers = nextWorkers
            If Not String.Equals(nextWorkersSig, _lastRepoWorkersSig, StringComparison.Ordinal) Then
                _lastRepoWorkersSig = nextWorkersSig
                workersChanged = True
            End If
        End If

        Dim nextPortfolioSig = BuildPortfolioContextSignature(_repo, _queueSnapshot, _walkSnapshot, _releasesSnapshot, _stopInfo)
        If Not String.Equals(nextPortfolioSig, _lastPortfolioSig, StringComparison.Ordinal) Then
            _lastPortfolioSig = nextPortfolioSig
            Dim newStamp = BuildContextStamp()
            If Not String.Equals(newStamp, _lastContextStamp, StringComparison.Ordinal) Then
                _lastContextStamp = newStamp
                RefreshWorkspaceAsync(force:=False)
            End If
        End If
        If workersChanged Then
            RefreshDrawerSessionsFromContext()
        End If
    End Sub

    Private Shared Function BuildPortfolioContextSignature(
        repo As RepoInfo,
        queueSnap As QueueSnapshot,
        walkSnap As WalkSnapshot,
        relSnap As ReleasesSnapshot,
        stopInfo As StopInfo) As String

        Dim repoPart = If(repo Is Nothing, "none",
            $"{repo.Key}:{repo.Rank}:{repo.Enabled}:{repo.IsHeld}:{repo.RegistryHold}:{repo.CurrentRelease}:{repo.ReleasePrepOpen}:{repo.ReleasePrepPhase}:{repo.ReleasePrepWarning}:{repo.RunnableRows}:{repo.IdleRows}:{repo.QueuedRows}")
        Dim qPart = If(queueSnap Is Nothing, "none", queueSnap.Stamp)
        Dim wPart = If(walkSnap IsNot Nothing AndAlso walkSnap.Ok, walkSnap.ReadAt.Ticks.ToString(CultureInfo.InvariantCulture), "none")
        Dim rPart = If(relSnap IsNot Nothing AndAlso relSnap.Ok, relSnap.ReadAt.Ticks.ToString(CultureInfo.InvariantCulture), "none")
        Dim sPart = If(stopInfo Is Nothing, "none", $"{stopInfo.Present}:{stopInfo.Level}:{stopInfo.Paused}:{stopInfo.TargetStops.Count}")
        Return String.Join("|", repoPart, qPart, wPart, rPart, sPart)
    End Function

    Private Shared Function BuildRepoWorkersSignature(repoKey As String, workers As List(Of WorkerInfo)) As String
        If workers Is Nothing OrElse workers.Count = 0 Then Return "0"
        Dim relevant = workers.Where(Function(w) w IsNot Nothing AndAlso (String.Equals(w.Repository, repoKey, StringComparison.OrdinalIgnoreCase) OrElse
                                     (Not String.IsNullOrWhiteSpace(w.DrainCarry) AndAlso w.DrainCarry.StartsWith(repoKey & ":", StringComparison.OrdinalIgnoreCase)))) _
                              .OrderBy(Function(w) w.Slot)
        Return String.Join(";", relevant.Select(Function(w) $"{w.Slot}:{w.Pid}:{w.Alive}:{w.Ticket}:{w.Agent}:{w.Model}:{w.SeenMinutes}"))
    End Function

    Private Function BuildContextStamp() As String
        Dim wsStamp = ProjectWorkspaceState.GetWorkspaceStamp(_repo)
        Dim walkStamp = If(_walkSnapshot IsNot Nothing AndAlso _walkSnapshot.Ok, _walkSnapshot.ReadAt.Ticks.ToString(CultureInfo.InvariantCulture), "none")
        Dim relStamp = If(_releasesSnapshot IsNot Nothing AndAlso _releasesSnapshot.Ok, _releasesSnapshot.ReadAt.Ticks.ToString(CultureInfo.InvariantCulture), "none")
        Dim qStamp = If(_queueSnapshot IsNot Nothing, _queueSnapshot.Stamp, "none")
        Dim heldBit = If(_repo IsNot Nothing AndAlso _repo.IsHeld, "H", "E")
        Dim enBit = If(_repo IsNot Nothing AndAlso _repo.Enabled, "1", "0")
        Return $"{wsStamp}|w={walkStamp}|r={relStamp}|q={qStamp}|h={heldBit}|en={enBit}"
    End Function

    Public Async Sub RefreshWorkspaceAsync(Optional force As Boolean = False)
        If IsDisposed Then Return
        If _isLoadingSnapshot Then
            _pendingReload = True
            If force Then _pendingForceReload = True
            Return
        End If

        Dim currentStamp = BuildContextStamp()
        If Not force AndAlso _lastSnapshot IsNot Nothing AndAlso String.Equals(currentStamp, _lastLoadedContextStamp, StringComparison.Ordinal) Then
            Return
        End If

        _isLoadingSnapshot = True
        _pendingReload = False
        _pendingForceReload = False

        Dim repoArg = _repo
        Dim allReposArg = _allRepos
        Dim queueArg = _queueSnapshot
        Dim walkArg = _walkSnapshot
        Dim releasesArg = _releasesSnapshot
        Dim stopArg = _stopInfo

        Try
            Dim snap = Await Task.Run(Function() ProjectWorkspaceState.LoadSnapshot(repoArg, allReposArg, queueArg, walkArg, releasesArg, stopArg))
            If IsDisposed Then Return
            _lastSnapshot = snap
            _lastLoadedContextStamp = currentStamp
            RenderSnapshot(snap)
        Catch ex As Exception
            If IsDisposed Then Return
            ShowNoticeBanner($"Could not load workspace for '{_repoKey}': {ex.Message}", isWarning:=True)
            _callbacks.LogMessage?.Invoke($"Project workspace refresh failed for '{_repoKey}': {ex.Message}")
        Finally
            _isLoadingSnapshot = False
            If Not IsDisposed AndAlso _pendingReload Then
                Dim nextForce = _pendingForceReload
                _pendingReload = False
                _pendingForceReload = False
                RefreshWorkspaceAsync(force:=nextForce)
            End If
        End Try
    End Sub

    ' ---- Rendering & theme ----

    Protected Overridable Function GetVisiblePackageGroups(snap As ProjectWorkspaceSnapshot) As IReadOnlyList(Of ProjectPackageGroup)
        If snap Is Nothing Then Return Array.Empty(Of ProjectPackageGroup)()
        Return ProjectWorkspaceState.BuildFilteredPackageGroups(snap, _activeSubTab, _searchText, _selectedStatuses)
    End Function

    Private Sub RenderSnapshot(snap As ProjectWorkspaceSnapshot)
        If snap Is Nothing OrElse IsDisposed Then Return
        Dim nextTitle = FormatWindowTitle(_repoKey, snap.CurrentRelease)
        If Not String.Equals(Me.Text, nextTitle, StringComparison.Ordinal) Then
            Me.Text = nextTitle
        End If
        RenderSnapshotHeader(snap)
        UpdateSubTabBadges(snap)
        RebuildStatusChips(snap)
        RenderQueueNotice(snap)
        RenderRankOverrideNotice(snap)
        TriggerValidationIfNeeded(snap)
        RenderQueueGrid(snap)
        UpdateSteeringToolbarState()
    End Sub

    Private Sub RenderSnapshotHeader(snap As ProjectWorkspaceSnapshot)
        Dim h = snap.Header
        Dim dark = ThemeService.IsDark

        ' 1. Project status badge (Enabled / Held / Frozen / Paused / Disabled)
        lblStatusBadge.Text = If(String.IsNullOrWhiteSpace(h.StatusBadgeText), "Unknown", h.StatusBadgeText)
        If h.IsFrozen Then
            ApplyBadgeColors(lblStatusBadge, BadgeDangerLightBack, BadgeDangerLightFore, BadgeDangerDarkBack, BadgeDangerDarkFore, dark)
        ElseIf h.IsPaused OrElse h.IsHeld Then
            ApplyBadgeColors(lblStatusBadge, MainForm.HeldLightBack, MainForm.HeldLightFore, MainForm.HeldDarkBack, MainForm.HeldDarkFore, dark)
        ElseIf h.Enabled Then
            ApplyBadgeColors(lblStatusBadge, BadgeGreenLightBack, BadgeGreenLightFore, BadgeGreenDarkBack, BadgeGreenDarkFore, dark)
        Else
            ApplyBadgeColors(lblStatusBadge, BadgeNeutralLightBack, BadgeNeutralLightFore, BadgeNeutralDarkBack, BadgeNeutralDarkFore, dark)
        End If
        _tip.SetToolTip(lblStatusBadge, $"Project status: {lblStatusBadge.Text} | Path: {snap.RepoPath}")

        ' 2. Release-prep phase badge
        If h.ReleasePrepOpen Then
            lblReleasePrepBadge.Text = $"Prep: {h.ReleasePrepPhase}"
            ApplyBadgeColors(lblReleasePrepBadge, BadgeInfoLightBack, BadgeInfoLightFore, BadgeInfoDarkBack, BadgeInfoDarkFore, dark)
            _tip.SetToolTip(lblReleasePrepBadge, $"Active release preparation phase: {h.ReleasePrepPhase}")
            lblReleasePrepBadge.Visible = True
        ElseIf h.ReleasePrepWarning <> "" Then
            lblReleasePrepBadge.Text = "Prep warning"
            ApplyBadgeColors(lblReleasePrepBadge, MainForm.HeldLightBack, MainForm.HeldLightFore, MainForm.HeldDarkBack, MainForm.HeldDarkFore, dark)
            _tip.SetToolTip(lblReleasePrepBadge, h.ReleasePrepWarning)
            lblReleasePrepBadge.Visible = True
        Else
            lblReleasePrepBadge.Visible = False
        End If

        ' 3. Last build badge
        Dim buildText = If(h.LastBuildText <> "", h.LastBuildText, "No build")
        lblLastBuildBadge.Text = $"Build: {buildText}"
        If h.UnpublishedCount > 0 Then
            ApplyBadgeColors(lblLastBuildBadge, MainForm.HeldLightBack, MainForm.HeldLightFore, MainForm.HeldDarkBack, MainForm.HeldDarkFore, dark)
        ElseIf h.LastBuildText <> "" Then
            ApplyBadgeColors(lblLastBuildBadge, BadgeNeutralLightBack, BadgeNeutralLightFore, BadgeNeutralDarkBack, BadgeNeutralDarkFore, dark)
        Else
            ApplyBadgeColors(lblLastBuildBadge, BadgeNeutralLightBack, BadgeNeutralLightFore, BadgeNeutralDarkBack, BadgeNeutralDarkFore, dark)
        End If
        Dim buildTip = If(h.LastBuildTooltip <> "", h.LastBuildTooltip, If(h.HasReleaseLedger, "No build recorded in release ledger", "No release ledger found for this project"))
        If h.UnpublishedCount > 0 Then
            buildTip &= Environment.NewLine & $"{h.UnpublishedCount.ToString(CultureInfo.InvariantCulture)} unpublished build(s)"
        End If
        _tip.SetToolTip(lblLastBuildBadge, buildTip)

        ' 4. Store review badges (dispose old dynamic labels before clearing)
        ClearStoreBadges()
        If h.StoreBadges IsNot Nothing AndAlso h.StoreBadges.Count > 0 Then
            pnlStoreBadges.SuspendLayout()
            For Each sb In h.StoreBadges
                If sb Is Nothing Then Continue For
                Dim badge = CreateBadgeLabel("lblStore_" & sb.ChannelKey, $"{sb.Header}: {sb.Text}")
                Select Case sb.Severity
                    Case >= 3
                        ApplyBadgeColors(badge, BadgeDangerLightBack, BadgeDangerLightFore, BadgeDangerDarkBack, BadgeDangerDarkFore, dark)
                    Case 2
                        ApplyBadgeColors(badge, MainForm.HeldLightBack, MainForm.HeldLightFore, MainForm.HeldDarkBack, MainForm.HeldDarkFore, dark)
                    Case 1
                        ApplyBadgeColors(badge, BadgeGreenLightBack, BadgeGreenLightFore, BadgeGreenDarkBack, BadgeGreenDarkFore, dark)
                    Case Else
                        ApplyBadgeColors(badge, BadgeNeutralLightBack, BadgeNeutralLightFore, BadgeNeutralDarkBack, BadgeNeutralDarkFore, dark)
                End Select
                If sb.Tooltip <> "" Then _tip.SetToolTip(badge, sb.Tooltip)
                pnlStoreBadges.Controls.Add(badge)
            Next
            pnlStoreBadges.Visible = (pnlStoreBadges.Controls.Count > 0)
            pnlStoreBadges.ResumeLayout(True)
        Else
            pnlStoreBadges.Visible = False
        End If

        ' 5. Nightly dot badge
        Select Case h.NightlyState
            Case NightlyDotState.Green
                lblNightlyBadge.Text = "● Nightly"
                ApplyBadgeColors(lblNightlyBadge, BadgeGreenLightBack, BadgeGreenLightFore, BadgeGreenDarkBack, BadgeGreenDarkFore, dark)
            Case NightlyDotState.Red
                lblNightlyBadge.Text = "● Nightly"
                ApplyBadgeColors(lblNightlyBadge, BadgeDangerLightBack, BadgeDangerLightFore, BadgeDangerDarkBack, BadgeDangerDarkFore, dark)
            Case NightlyDotState.Stale
                lblNightlyBadge.Text = "● Nightly stale"
                ApplyBadgeColors(lblNightlyBadge, MainForm.HeldLightBack, MainForm.HeldLightFore, MainForm.HeldDarkBack, MainForm.HeldDarkFore, dark)
            Case Else
                lblNightlyBadge.Text = "○ Nightly"
                ApplyBadgeColors(lblNightlyBadge, BadgeNeutralLightBack, BadgeNeutralLightFore, BadgeNeutralDarkBack, BadgeNeutralDarkFore, dark)
        End Select
        _tip.SetToolTip(lblNightlyBadge, If(h.NightlyTooltip <> "", h.NightlyTooltip, "Nightly status unavailable"))

        ' 6. Closed since last build badge
        lblClosedSinceBuild.Text = If(h.ClosedSinceBuildText <> "", h.ClosedSinceBuildText, "No build recorded")
        If h.ClosedSinceBuildCount.HasValue AndAlso h.ClosedSinceBuildCount.Value >= 10 Then
            ApplyBadgeColors(lblClosedSinceBuild, MainForm.HeldLightBack, MainForm.HeldLightFore, MainForm.HeldDarkBack, MainForm.HeldDarkFore, dark)
        Else
            ApplyBadgeColors(lblClosedSinceBuild, BadgeNeutralLightBack, BadgeNeutralLightFore, BadgeNeutralDarkBack, BadgeNeutralDarkFore, dark)
        End If
        _tip.SetToolTip(lblClosedSinceBuild, "Implemented tickets updated since the latest recorded build")

        ' 7. Calm summary line
        lblSubSummary.Text = $"{h.ActiveQueueCount.ToString(CultureInfo.InvariantCulture)} queued | {h.ReleaseReadyCount.ToString(CultureInfo.InvariantCulture)} ready | updated {snap.ReadAt:HH:mm:ss}"
        lblSubSummary.ForeColor = ThemeService.Palette.TextMuted
    End Sub

    Private Sub ClearStoreBadges()
        If pnlStoreBadges Is Nothing Then Return
        pnlStoreBadges.SuspendLayout()
        While pnlStoreBadges.Controls.Count > 0
            Dim ctrl = pnlStoreBadges.Controls(0)
            pnlStoreBadges.Controls.RemoveAt(0)
            ctrl.Dispose()
        End While
        pnlStoreBadges.ResumeLayout(False)
    End Sub

    Private Sub RenderQueueNotice(snap As ProjectWorkspaceSnapshot)
        UpdateRecoveryBanner(snap)
        If snap.Warnings Is Nothing OrElse snap.Warnings.Count = 0 Then
            pnlQueueNotice.Visible = False
            lblQueueNotice.Text = ""
            Return
        End If

        ' When the recovery banner is visible, avoid repeating missing-queue or syntax warnings twice.
        If pnlRecoveryBanner IsNot Nothing AndAlso pnlRecoveryBanner.Visible Then
            pnlQueueNotice.Visible = False
            lblQueueNotice.Text = ""
            Return
        End If

        Dim firstMsg = snap.Warnings(0).Message
        Dim extra = snap.Warnings.Count - 1
        Dim headline = If(extra > 0, $"{firstMsg} (+{extra.ToString(CultureInfo.InvariantCulture)} more warning(s) - hover to inspect)", firstMsg)
        ShowNoticeBanner(headline, isWarning:=True)
        _tip.SetToolTip(lblQueueNotice, String.Join(Environment.NewLine, snap.Warnings.Select(Function(w) w.Message)))
    End Sub

    Private Sub ShowNoticeBanner(message As String, isWarning As Boolean)
        Dim dark = ThemeService.IsDark
        lblQueueNotice.Text = message
        If isWarning Then
            pnlQueueNotice.BackColor = If(dark, MainForm.HeldDarkBack, MainForm.HeldLightBack)
            lblQueueNotice.ForeColor = If(dark, MainForm.HeldDarkFore, MainForm.HeldLightFore)
        Else
            pnlQueueNotice.BackColor = If(dark, BadgeInfoDarkBack, BadgeInfoLightBack)
            lblQueueNotice.ForeColor = If(dark, BadgeInfoDarkFore, BadgeInfoLightFore)
        End If
        pnlQueueNotice.Visible = True
    End Sub

    Private Sub RenderQueueGrid(snap As ProjectWorkspaceSnapshot)
        If snap Is Nothing OrElse IsDisposed Then Return
        Dim p = ThemeService.Palette
        Dim dark = ThemeService.IsDark
        Dim groups = GetVisiblePackageGroups(snap)

        Dim sigSb As New StringBuilder()
        sigSb.Append(If(dark, "D", "L")).Append("|"c)
        For Each grp In groups
            If grp Is Nothing Then Continue For
            Dim expanded = IsGroupExpandedForCurrentView(grp)
            sigSb.Append("G:").Append(grp.PackageKey).Append(":"c).Append(If(expanded, "1", "0")).Append(":"c) _
                 .Append(If(grp.IsCurrentRelease, "1", "0")).Append(":"c).Append(FormatPackageHeaderSummary(grp, expanded)).Append(";"c)
            If expanded Then
                For Each t In grp.Tickets
                    If t Is Nothing Then Continue For
                    sigSb.Append("T:").Append(t.Id).Append(":"c).Append(t.Status).Append(":"c) _
                         .Append(If(t.IsPinned, "P", "")).Append(If(t.IsTaken, "A", "")).Append(If(t.IsIdle, "I", "")).Append(If(t.IsHeld, "H", "")).Append(":"c) _
                         .Append(t.Title).Append(":"c).Append(t.ComplexityText).Append(":"c).Append(t.AgeText).Append(":"c) _
                         .Append(t.BlockerSummary).Append(":"c).Append(FormatGlobalPositionText(t)).Append(";"c)
                Next
            End If
        Next
        Dim nextGridSig = sigSb.ToString()
        If String.Equals(nextGridSig, _lastQueueGridRenderSig, StringComparison.Ordinal) AndAlso dgvQueue.Rows.Count > 0 Then
            UpdateSteeringToolbarState()
            Return
        End If
        _lastQueueGridRenderSig = nextGridSig

        _isRenderingGrid = True
        Dim saved = SaveGridState()

        ThemeService.BeginControlUpdate(dgvQueue)
        dgvQueue.SuspendLayout()
        Dim totalVisibleTickets = 0
        Try
            dgvQueue.Rows.Clear()
            For Each grp In groups
                If grp Is Nothing Then Continue For
                totalVisibleTickets += grp.Tickets.Count
                Dim expanded = IsGroupExpandedForCurrentView(grp)
                Dim hdrText = FormatPackageHeaderText(grp, expanded)
                Dim hdrSummary = FormatPackageHeaderSummary(grp, expanded)
                Dim hdrIdx = dgvQueue.Rows.Add(hdrText, hdrSummary, "", "", "", "", "", "")
                Dim hdrRow = dgvQueue.Rows(hdrIdx)
                hdrRow.Tag = New QueueGridRowEntry With {
                    .Kind = QueueGridRowKind.PackageHeader,
                    .PackageKey = grp.PackageKey,
                    .Group = grp,
                    .RowKey = "pkg|" & grp.PackageKey
                }

                Dim hdrBack = If(grp.IsCurrentRelease,
                    If(dark, BadgeInfoDarkBack, BadgeInfoLightBack),
                    If(dark, GroupHeaderDarkBack, GroupHeaderLightBack))
                Dim hdrFore = If(grp.IsCurrentRelease,
                    If(dark, BadgeInfoDarkFore, BadgeInfoLightFore),
                    If(dark, GroupHeaderDarkFore, GroupHeaderLightFore))

                hdrRow.DefaultCellStyle.BackColor = hdrBack
                hdrRow.DefaultCellStyle.ForeColor = hdrFore
                hdrRow.DefaultCellStyle.SelectionBackColor = hdrBack
                hdrRow.DefaultCellStyle.SelectionForeColor = hdrFore
                If _headerFont IsNot Nothing Then hdrRow.DefaultCellStyle.Font = _headerFont
                For Each cell As DataGridViewCell In hdrRow.Cells
                    cell.ToolTipText = "Click, Space, or Enter to expand or collapse this release package"
                Next

                If Not expanded Then Continue For

                For Each t In grp.Tickets
                    If t Is Nothing Then Continue For
                    Dim idPrefix = If(t.IsPinned, "📌 ", "") & If(t.IsTaken, "▶ ", "")
                    Dim idDisplay = idPrefix & t.Id
                    Dim gradeDisplay = If(t.ComplexityText <> "", t.ComplexityText, "-")
                    Dim ageDisplay = If(t.AgeText <> "", t.AgeText, "-")
                    Dim idleDisplay = FormatIdleWarningText(t)
                    Dim blockerDisplay = t.BlockerSummary
                    Dim globalDisplay = FormatGlobalPositionText(t)

                    Dim rIdx = dgvQueue.Rows.Add(idDisplay, t.Title, t.Status, gradeDisplay, ageDisplay, idleDisplay, blockerDisplay, globalDisplay)
                    Dim row = dgvQueue.Rows(rIdx)
                    row.Tag = New QueueGridRowEntry With {
                        .Kind = QueueGridRowKind.TicketRow,
                        .PackageKey = grp.PackageKey,
                        .Group = grp,
                        .Ticket = t,
                        .RowKey = "tkt|" & t.Id
                    }

                    If t.IsPinned AndAlso _boldFont IsNot Nothing Then
                        row.Cells("colTicketId").Style.Font = _boldFont
                    End If

                    row.Cells("colTicketId").ToolTipText = BuildTicketIdTooltip(t)
                    row.Cells("colTitle").ToolTipText = If(t.StatusNote <> "", $"{t.Title}{Environment.NewLine}{t.StatusNote}", t.Title)
                    If t.UpdatedRaw <> "" Then row.Cells("colAge").ToolTipText = $"Last updated: {t.UpdatedRaw}"

                    ApplyStatusCellStyle(row.Cells("colStatus"), t, dark, p)

                    If t.IsIdle Then
                        Dim idleCell = row.Cells("colIdle")
                        idleCell.Style.BackColor = If(dark, MainForm.HeldDarkBack, MainForm.HeldLightBack)
                        idleCell.Style.ForeColor = If(dark, MainForm.HeldDarkFore, MainForm.HeldLightFore)
                        idleCell.Style.SelectionBackColor = If(dark, MainForm.HeldDarkSelBack, MainForm.HeldLightSelBack)
                        idleCell.Style.SelectionForeColor = If(dark, MainForm.HeldDarkSelFore, MainForm.HeldLightSelFore)
                        idleCell.ToolTipText = If(t.IdleMarker <> "", t.IdleMarker, "Ticket held idle after repeated non-progressing passes")
                    End If

                    If blockerDisplay <> "" Then
                        row.Cells("colBlockers").Style.ForeColor = p.StatusWarning
                        row.Cells("colBlockers").ToolTipText = $"Waiting on: {blockerDisplay}"
                    End If

                    row.Cells("colGlobalPos").ToolTipText = BuildGlobalPositionTooltip(t)
                    If t.IsHeld Then
                        row.Cells("colGlobalPos").Style.ForeColor = p.TextMuted
                    End If
                Next
            Next
        Finally
            dgvQueue.ResumeLayout(True)
            RestoreGridState(saved)
            ThemeService.EndControlUpdate(dgvQueue)
            _isRenderingGrid = False
        End Try
        UpdateEmptyStateAndSummary(snap, totalVisibleTickets)
        UpdateSteeringToolbarState()
    End Sub

    Private Sub ApplyCustomTheme()
        Dim p = ThemeService.Palette
        pnlSnapshotHeader.BackColor = p.SurfaceSunken
        pnlStoreBadges.BackColor = p.SurfaceSunken
        lblSubSummary.ForeColor = p.TextMuted
        pnlContentHost.BackColor = p.WindowBackground
        ApplyFiltersAndRecoveryTheme()
        ApplySteeringTheme()
        ApplyDrawerTheme()
        If _lastSnapshot IsNot Nothing Then
            RenderSnapshotHeader(_lastSnapshot)
            RenderQueueNotice(_lastSnapshot)
        End If
    End Sub

    Private Shared Sub ApplyBadgeColors(lbl As Label, lightBack As Color, lightFore As Color, darkBack As Color, darkFore As Color, dark As Boolean)
        lbl.BackColor = If(dark, darkBack, lightBack)
        lbl.ForeColor = If(dark, darkFore, lightFore)
    End Sub

    Private Shared Sub ApplyStatusCellStyle(cell As DataGridViewCell, t As ProjectTicketRow, dark As Boolean, p As ThemePalette)
        Dim st = If(t.Status, "").Trim()
        If t.HasStatusDrift Then
            cell.ToolTipText = $"Queue file shows '{t.QueueStatus}', catalog shows '{t.Status}'"
        Else
            cell.ToolTipText = st
        End If

        If t.IsTicketHeld OrElse String.Equals(st, "BlockQuestions", StringComparison.OrdinalIgnoreCase) OrElse t.HasPendingApproval Then
            cell.Style.BackColor = If(dark, MainForm.HeldDarkBack, MainForm.HeldLightBack)
            cell.Style.ForeColor = If(dark, MainForm.HeldDarkFore, MainForm.HeldLightFore)
            cell.Style.SelectionBackColor = If(dark, MainForm.HeldDarkSelBack, MainForm.HeldLightSelBack)
            cell.Style.SelectionForeColor = If(dark, MainForm.HeldDarkSelFore, MainForm.HeldLightSelFore)
        ElseIf String.Equals(st, "In Progress", StringComparison.OrdinalIgnoreCase) OrElse t.IsTaken Then
            cell.Style.BackColor = If(dark, BadgeInfoDarkBack, BadgeInfoLightBack)
            cell.Style.ForeColor = If(dark, BadgeInfoDarkFore, BadgeInfoLightFore)
            cell.Style.SelectionBackColor = If(dark, BadgeInfoDarkBack, BadgeInfoLightBack)
            cell.Style.SelectionForeColor = If(dark, BadgeInfoDarkFore, BadgeInfoLightFore)
        ElseIf String.Equals(st, "Implemented", StringComparison.OrdinalIgnoreCase) OrElse String.Equals(st, "Verified", StringComparison.OrdinalIgnoreCase) Then
            cell.Style.BackColor = If(dark, BadgeGreenDarkBack, BadgeGreenLightBack)
            cell.Style.ForeColor = If(dark, BadgeGreenDarkFore, BadgeGreenLightFore)
            cell.Style.SelectionBackColor = If(dark, BadgeGreenDarkBack, BadgeGreenLightBack)
            cell.Style.SelectionForeColor = If(dark, BadgeGreenDarkFore, BadgeGreenLightFore)
        ElseIf String.Equals(st, "BlockByOtherTask", StringComparison.OrdinalIgnoreCase) OrElse String.Equals(st, "BlockExternal", StringComparison.OrdinalIgnoreCase) Then
            cell.Style.BackColor = If(dark, BadgeDangerDarkBack, BadgeDangerLightBack)
            cell.Style.ForeColor = If(dark, BadgeDangerDarkFore, BadgeDangerLightFore)
            cell.Style.SelectionBackColor = If(dark, BadgeDangerDarkBack, BadgeDangerLightBack)
            cell.Style.SelectionForeColor = If(dark, BadgeDangerDarkFore, BadgeDangerLightFore)
        Else
            cell.Style.ForeColor = p.TextPrimary
        End If
    End Sub

    Private Shared Function BuildTicketIdTooltip(t As ProjectTicketRow) As String
        Dim parts As New List(Of String) From {t.TicketToken}
        If t.IsPinned Then parts.Add("Pinned at top of project queue")
        If t.IsTaken Then parts.Add(If(t.TakenMarker <> "", t.TakenMarker, "Taken by an active worker"))
        If t.SpecFilePath <> "" Then parts.Add($"Double-click to open: {t.SpecFilePath}")
        Return String.Join(Environment.NewLine, parts)
    End Function

    Private Shared Function BuildGlobalPositionTooltip(t As ProjectTicketRow) As String
        Dim parts As New List(Of String)()
        If t.GlobalQueuePosition.HasValue Then
            parts.Add($"Global queue position: #{t.GlobalQueuePosition.Value.ToString(CultureInfo.InvariantCulture)}")
        Else
            parts.Add("Not currently listed in the global queue")
        End If
        If t.WalkState <> "" Then parts.Add($"Walk state: {t.WalkState}")
        If t.WalkFreesCount > 0 Then parts.Add($"Unblocks {t.WalkFreesCount.ToString(CultureInfo.InvariantCulture)} queued row(s)")
        If t.HasHigherRankedProject Then parts.Add($"Higher-ranked project(s): {String.Join(", ", t.HigherRankedProjects)}")
        Return String.Join(Environment.NewLine, parts)
    End Function

    ' ---- Grid interaction ----

    Private Sub OnQueueCellClick(sender As Object, e As DataGridViewCellEventArgs)
        If _isRenderingGrid OrElse e.RowIndex < 0 OrElse e.RowIndex >= dgvQueue.Rows.Count Then Return
        Dim entry = TryCast(dgvQueue.Rows(e.RowIndex).Tag, QueueGridRowEntry)
        If entry Is Nothing Then Return
        If entry.Kind = QueueGridRowKind.PackageHeader Then
            TogglePackageGroup(entry.Group)
        End If
    End Sub

    Private Sub OnQueueCellDoubleClick(sender As Object, e As DataGridViewCellEventArgs)
        If _isRenderingGrid OrElse e.RowIndex < 0 OrElse e.RowIndex >= dgvQueue.Rows.Count Then Return
        Dim entry = TryCast(dgvQueue.Rows(e.RowIndex).Tag, QueueGridRowEntry)
        If entry Is Nothing Then Return
        If entry.Kind = QueueGridRowKind.TicketRow AndAlso entry.Ticket IsNot Nothing Then
            OpenTicketSpec(entry.Ticket)
        End If
    End Sub

    Private Sub OnQueueKeyDown(sender As Object, e As KeyEventArgs)
        If dgvQueue.SelectedRows.Count = 0 Then Return
        Dim entry = TryCast(dgvQueue.SelectedRows(0).Tag, QueueGridRowEntry)
        If entry Is Nothing Then Return

        If entry.Kind = QueueGridRowKind.PackageHeader Then
            Dim expanded = IsGroupExpanded(entry.Group, _groupExpandedOverrides)
            If e.KeyCode = Keys.Enter OrElse e.KeyCode = Keys.Space Then
                TogglePackageGroup(entry.Group)
                e.Handled = True
                e.SuppressKeyPress = True
            ElseIf e.KeyCode = Keys.Left AndAlso expanded Then
                SetPackageGroupExpanded(entry.Group, False)
                e.Handled = True
            ElseIf e.KeyCode = Keys.Right AndAlso Not expanded Then
                SetPackageGroupExpanded(entry.Group, True)
                e.Handled = True
            End If
        ElseIf entry.Kind = QueueGridRowKind.TicketRow AndAlso entry.Ticket IsNot Nothing Then
            If e.Alt AndAlso e.KeyCode = Keys.Up Then
                MoveSelectedTicketByDeltaAsync(-1)
                e.Handled = True
                e.SuppressKeyPress = True
            ElseIf e.Alt AndAlso e.KeyCode = Keys.Down Then
                MoveSelectedTicketByDeltaAsync(1)
                e.Handled = True
                e.SuppressKeyPress = True
            ElseIf e.KeyCode = Keys.Enter Then
                OpenTicketSpec(entry.Ticket)
                e.Handled = True
                e.SuppressKeyPress = True
            End If
        End If
    End Sub

    Private Sub TogglePackageGroup(group As ProjectPackageGroup)
        If group Is Nothing Then Return
        SetPackageGroupExpanded(group, Not IsGroupExpanded(group, _groupExpandedOverrides))
    End Sub

    Private Sub SetPackageGroupExpanded(group As ProjectPackageGroup, expanded As Boolean)
        If group Is Nothing Then Return
        _groupExpandedOverrides(group.PackageKey) = expanded
        If _lastSnapshot IsNot Nothing Then
            RenderQueueGrid(_lastSnapshot)
        End If
    End Sub

    Private Sub OpenTicketSpec(ticket As ProjectTicketRow)
        If ticket Is Nothing OrElse String.IsNullOrWhiteSpace(ticket.Id) Then Return
        If _callbacks.OpenTicketSpec IsNot Nothing Then
            _callbacks.OpenTicketSpec.Invoke(_repoKey, ticket.Id)
            Return
        End If
        If Not String.IsNullOrWhiteSpace(ticket.SpecFilePath) AndAlso File.Exists(ticket.SpecFilePath) Then
            Dim err = PqCli.OpenFileWithDefaultApp(ticket.SpecFilePath)
            If err IsNot Nothing Then
                _callbacks.LogMessage?.Invoke($"Cannot open {ticket.SpecFilePath}: {err}")
            End If
        Else
            _callbacks.LogMessage?.Invoke($"No spec file found for {_repoKey}:{ticket.Id}.")
        End If
    End Sub

    Private Function SaveGridState() As GridViewState
        Dim st As New GridViewState With {
            .FirstRow = If(dgvQueue.Rows.Count > 0, dgvQueue.FirstDisplayedScrollingRowIndex, -1),
            .HorizOffset = dgvQueue.HorizontalScrollingOffset,
            .SelectedKey = ""
        }
        If dgvQueue.SelectedRows.Count > 0 Then
            Dim entry = TryCast(dgvQueue.SelectedRows(0).Tag, QueueGridRowEntry)
            If entry IsNot Nothing Then st.SelectedKey = entry.RowKey
        End If
        Return st
    End Function

    Private Sub RestoreGridState(state As GridViewState)
        dgvQueue.ClearSelection()
        If Not String.IsNullOrEmpty(state.SelectedKey) Then
            For i = 0 To dgvQueue.Rows.Count - 1
                Dim entry = TryCast(dgvQueue.Rows(i).Tag, QueueGridRowEntry)
                If entry IsNot Nothing AndAlso String.Equals(entry.RowKey, state.SelectedKey, StringComparison.Ordinal) Then
                    dgvQueue.Rows(i).Selected = True
                    Try
                        dgvQueue.CurrentCell = dgvQueue.Rows(i).Cells(0)
                    Catch
                    End Try
                    Exit For
                End If
            Next
        End If
        If state.FirstRow >= 0 AndAlso state.FirstRow < dgvQueue.Rows.Count Then
            Try
                dgvQueue.FirstDisplayedScrollingRowIndex = state.FirstRow
            Catch
            End Try
        End If
        If state.HorizOffset > 0 Then
            Try
                dgvQueue.HorizontalScrollingOffset = state.HorizOffset
            Catch
            End Try
        End If
    End Sub
End Class
