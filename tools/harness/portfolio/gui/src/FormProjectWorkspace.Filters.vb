Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Linq

''' <summary>
''' Sub-tab toggle pills, live search, persistent status filter chips, raw queue file escape hatch,
''' and plain-language missing/drift recovery banner for FormProjectWorkspace (CANONR-0974).
''' </summary>
Public Partial Class FormProjectWorkspace
    Private Const FilterKeySubTab As String = "subTab"
    Private Const FilterKeySearch As String = "search"
    Private Const FilterKeyStatuses As String = "statuses"
    Private Const MaxInlineRecoveryLines As Integer = 5

    Private _activeSubTab As ProjectSubTab = ProjectSubTab.ActiveQueue
    Private _searchText As String = ""
    Private _selectedStatuses As New HashSet(Of String)(StringComparer.OrdinalIgnoreCase)
    Private _suppressFilterEvents As Boolean = False

    Private _lastValidationResult As QueueValidationResult = Nothing
    Private _lastValidatedQueueStamp As String = ""
    Private _isValidatingQueue As Boolean = False
    Private _pendingValidation As Boolean = False
    Private _isRecoveryBusy As Boolean = False
    Private _currentBannerSignature As String = ""
    Private _dismissedBannerSignature As String = ""

    Private ReadOnly _statusChipButtons As New List(Of Button)()

    ' Filter bar & sub-tab controls.
    Protected pnlFilterBar As TableLayoutPanel
    Protected pnlSubTabRow As FlowLayoutPanel
    Protected btnTabActiveQueue As Button
    Protected btnTabReleaseReady As Button
    Protected btnTabWaitingOwner As Button
    Protected btnTabBlockedExternal As Button
    Protected lblSearch As Label
    Protected txtSearch As TextBox
    Protected btnClearSearch As Button
    Protected btnOpenRawQueue As Button

    Protected pnlStatusChipsRow As FlowLayoutPanel
    Protected lblStatusChipsTitle As Label
    Protected btnClearFilters As Button

    ' Plain-language recovery banner controls.
    Protected pnlRecoveryBanner As TableLayoutPanel
    Protected lblRecoveryHeadline As Label
    Protected lblRecoveryDetails As Label
    Protected pnlRecoveryActions As FlowLayoutPanel
    Protected btnRecoverReconcile As Button
    Protected btnRecoverSeed As Button
    Protected btnRecoverOpenRaw As Button
    Protected btnRecoverDismiss As Button

    ' Empty filtered view notice.
    Protected pnlEmptyState As FlowLayoutPanel
    Protected lblEmptyState As Label
    Protected btnEmptyClearFilters As Button

    Public ReadOnly Property ActiveSubTab As ProjectSubTab
        Get
            Return _activeSubTab
        End Get
    End Property

    Public ReadOnly Property SearchFilterText As String
        Get
            Return _searchText
        End Get
    End Property

    Public ReadOnly Property SelectedStatusFilters As IReadOnlyCollection(Of String)
        Get
            Return _selectedStatuses.ToList()
        End Get
    End Property

    Public Sub SetActiveSubTab(tab As ProjectSubTab)
        If _activeSubTab = tab Then Return
        _activeSubTab = tab
        SaveFilterStateToPersisted()
        If _lastSnapshot IsNot Nothing AndAlso Not IsDisposed Then
            RenderSnapshot(_lastSnapshot)
        End If
    End Sub

    Public Function HasActiveSearchOrStatusFilter() As Boolean
        Return Not String.IsNullOrWhiteSpace(_searchText) OrElse _selectedStatuses.Count > 0
    End Function

    ' ---- Control initialization ----

    Private Sub InitializeFilterAndRecoveryUi()
        ' Sub-tab pills, live search, raw escape hatch, and status chip row.
        pnlFilterBar = New TableLayoutPanel With {
            .Name = "pnlFilterBar",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .ColumnCount = 1,
            .RowCount = 2,
            .Margin = New Padding(0),
            .Padding = New Padding(8, 4, 8, 4)
        }
        pnlFilterBar.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlFilterBar.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        pnlFilterBar.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        pnlSubTabRow = New FlowLayoutPanel With {
            .Name = "pnlSubTabRow",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .WrapContents = True,
            .Margin = New Padding(0, 0, 0, 3),
            .Padding = New Padding(0)
        }

        btnTabActiveQueue = CreateSubTabButton(
            "btnTabActiveQueue",
            "Active Queue (0)",
            ProjectSubTab.ActiveQueue,
            "Show active unfinished work from this project's private queue")
        btnTabReleaseReady = CreateSubTabButton(
            "btnTabReleaseReady",
            "Release Ready (0)",
            ProjectSubTab.ReleaseReady,
            "Show Implemented, Verified, and BlockNeedUserTest tickets ready to release")
        btnTabWaitingOwner = CreateSubTabButton(
            "btnTabWaitingOwner",
            "Waiting on Owner (0)",
            ProjectSubTab.WaitingOnOwner,
            "Show tickets with pending questions, approvals, or owner actions")
        btnTabBlockedExternal = CreateSubTabButton(
            "btnTabBlockedExternal",
            "Blocked/External (0)",
            ProjectSubTab.BlockedExternal,
            "Show tickets blocked by other tasks or external approvals")

        lblSearch = New Label With {
            .Name = "lblSearch",
            .Text = "&Search:",
            .AutoSize = True,
            .Margin = New Padding(10, 6, 3, 2)
        }

        txtSearch = New TextBox With {
            .Name = "txtSearch",
            .Width = 220,
            .Margin = New Padding(0, 3, 4, 2),
            .PlaceholderText = "ID, title, slug, status, or blocker..",
            .AccessibleName = "Search project tickets"
        }
        _tip.SetToolTip(txtSearch, "Live filter by ticket ID, title, slug, status, or blocker link (Ctrl+F to focus)")
        AddHandler txtSearch.TextChanged, AddressOf OnSearchTextChanged
        AddHandler txtSearch.KeyDown, AddressOf OnSearchKeyDown

        btnClearSearch = New Button With {
            .Name = "btnClearSearch",
            .Text = "Clear",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(48, 25),
            .Padding = New Padding(5, 0, 5, 0),
            .Margin = New Padding(0, 2, 10, 2),
            .Enabled = False,
            .AccessibleName = "Clear search text"
        }
        _tip.SetToolTip(btnClearSearch, "Clear the live search box")
        AddHandler btnClearSearch.Click, AddressOf OnClearSearchClick

        btnOpenRawQueue = New Button With {
            .Name = "btnOpenRawQueue",
            .Text = "Open Raw Queue File",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(130, 26),
            .Padding = New Padding(8, 0, 8, 0),
            .Margin = New Padding(4, 2, 2, 2),
            .AccessibleName = "Open raw queue file"
        }
        _tip.SetToolTip(btnOpenRawQueue, $"Open {GetExpectedQueueDisplayPath()} in your default editor")
        AddHandler btnOpenRawQueue.Click, AddressOf OnOpenRawQueueClick

        pnlSubTabRow.Controls.AddRange({
            btnTabActiveQueue,
            btnTabReleaseReady,
            btnTabWaitingOwner,
            btnTabBlockedExternal,
            lblSearch,
            txtSearch,
            btnClearSearch,
            btnOpenRawQueue
        })

        pnlStatusChipsRow = New FlowLayoutPanel With {
            .Name = "pnlStatusChipsRow",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .WrapContents = True,
            .Margin = New Padding(0),
            .Padding = New Padding(0)
        }

        lblStatusChipsTitle = New Label With {
            .Name = "lblStatusChipsTitle",
            .Text = "Status:",
            .AutoSize = True,
            .UseMnemonic = False,
            .Margin = New Padding(0, 5, 6, 2)
        }

        btnClearFilters = New Button With {
            .Name = "btnClearFilters",
            .Text = "Clear Filters",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(82, 24),
            .Padding = New Padding(6, 0, 6, 0),
            .Margin = New Padding(6, 1, 2, 1),
            .Visible = False,
            .AccessibleName = "Clear search and status filters"
        }
        _tip.SetToolTip(btnClearFilters, "Clear active search text and all selected status chips")
        AddHandler btnClearFilters.Click, AddressOf OnClearFiltersClick

        pnlStatusChipsRow.Controls.Add(lblStatusChipsTitle)
        pnlStatusChipsRow.Controls.Add(btnClearFilters)

        pnlFilterBar.Controls.Add(pnlSubTabRow, 0, 0)
        pnlFilterBar.Controls.Add(pnlStatusChipsRow, 0, 1)

        ' Plain-language missing-queue and drift/syntax recovery banner.
        pnlRecoveryBanner = New TableLayoutPanel With {
            .Name = "pnlRecoveryBanner",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .ColumnCount = 1,
            .RowCount = 3,
            .Visible = False,
            .Margin = New Padding(0),
            .Padding = New Padding(10, 6, 10, 6)
        }
        pnlRecoveryBanner.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlRecoveryBanner.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        pnlRecoveryBanner.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        pnlRecoveryBanner.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        lblRecoveryHeadline = New Label With {
            .Name = "lblRecoveryHeadline",
            .AutoSize = True,
            .UseMnemonic = False,
            .Dock = DockStyle.Fill,
            .Margin = New Padding(0, 0, 0, 2),
            .AccessibleName = "Queue recovery headline"
        }

        lblRecoveryDetails = New Label With {
            .Name = "lblRecoveryDetails",
            .AutoSize = True,
            .UseMnemonic = False,
            .Dock = DockStyle.Fill,
            .Margin = New Padding(0, 0, 0, 5),
            .AccessibleName = "Queue recovery details"
        }

        pnlRecoveryActions = New FlowLayoutPanel With {
            .Name = "pnlRecoveryActions",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .WrapContents = True,
            .Margin = New Padding(0),
            .Padding = New Padding(0)
        }

        btnRecoverReconcile = New Button With {
            .Name = "btnRecoverReconcile",
            .Text = "Reconcile Queue",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(112, 26),
            .Padding = New Padding(8, 0, 8, 0),
            .Margin = New Padding(0, 0, 6, 0),
            .AccessibleName = "Reconcile queue with catalog"
        }
        _tip.SetToolTip(btnRecoverReconcile, "Run release-queue.ps1 -Reconcile to sync the queue file with the catalog")
        AddHandler btnRecoverReconcile.Click, AddressOf OnRecoverReconcileClick

        btnRecoverSeed = New Button With {
            .Name = "btnRecoverSeed",
            .Text = "Seed Queue..",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(100, 26),
            .Padding = New Padding(8, 0, 8, 0),
            .Margin = New Padding(0, 0, 6, 0),
            .AccessibleName = "Seed queue from catalog"
        }
        _tip.SetToolTip(btnRecoverSeed, "Prompt for a release number and seed the queue from the project's ledger")
        AddHandler btnRecoverSeed.Click, AddressOf OnRecoverSeedClick

        btnRecoverOpenRaw = New Button With {
            .Name = "btnRecoverOpenRaw",
            .Text = "Open Raw File",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(100, 26),
            .Padding = New Padding(8, 0, 8, 0),
            .Margin = New Padding(0, 0, 6, 0),
            .AccessibleName = "Open raw queue file from recovery banner"
        }
        _tip.SetToolTip(btnRecoverOpenRaw, "Open RELEASE_QUEUE.md (or its folder if missing)")
        AddHandler btnRecoverOpenRaw.Click, AddressOf OnOpenRawQueueClick

        btnRecoverDismiss = New Button With {
            .Name = "btnRecoverDismiss",
            .Text = "Dismiss",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(72, 26),
            .Padding = New Padding(8, 0, 8, 0),
            .Margin = New Padding(0),
            .AccessibleName = "Dismiss recovery banner"
        }
        _tip.SetToolTip(btnRecoverDismiss, "Hide this banner until the queue issues change")
        AddHandler btnRecoverDismiss.Click, AddressOf OnRecoverDismissClick

        pnlRecoveryActions.Controls.AddRange({
            btnRecoverReconcile,
            btnRecoverSeed,
            btnRecoverOpenRaw,
            btnRecoverDismiss
        })

        pnlRecoveryBanner.Controls.Add(lblRecoveryHeadline, 0, 0)
        pnlRecoveryBanner.Controls.Add(lblRecoveryDetails, 0, 1)
        pnlRecoveryBanner.Controls.Add(pnlRecoveryActions, 0, 2)

        ' Empty state strip shown above the grid when no tickets match the active sub-tab or filters.
        pnlEmptyState = New FlowLayoutPanel With {
            .Name = "pnlEmptyState",
            .Dock = DockStyle.Top,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .WrapContents = True,
            .Visible = False,
            .Padding = New Padding(10, 6, 10, 6)
        }

        lblEmptyState = New Label With {
            .Name = "lblEmptyState",
            .Text = "No tickets match the current view or filters.",
            .AutoSize = True,
            .UseMnemonic = False,
            .Margin = New Padding(0, 5, 8, 2)
        }

        btnEmptyClearFilters = New Button With {
            .Name = "btnEmptyClearFilters",
            .Text = "Clear Filters",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(82, 24),
            .Padding = New Padding(6, 0, 6, 0),
            .Margin = New Padding(0, 1, 0, 1),
            .Visible = False,
            .AccessibleName = "Clear filters from empty state"
        }
        AddHandler btnEmptyClearFilters.Click, AddressOf OnClearFiltersClick

        pnlEmptyState.Controls.Add(lblEmptyState)
        pnlEmptyState.Controls.Add(btnEmptyClearFilters)
    End Sub

    Private Function CreateSubTabButton(name As String, text As String, targetTab As ProjectSubTab, tooltip As String) As Button
        Dim btn As New Button With {
            .Name = name,
            .Text = text,
            .Tag = targetTab,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(96, 26),
            .Padding = New Padding(8, 0, 8, 0),
            .Margin = New Padding(0, 2, 5, 2),
            .AccessibleName = text,
            .AccessibleRole = AccessibleRole.PushButton
        }
        _tip.SetToolTip(btn, tooltip)
        AddHandler btn.Click, AddressOf OnSubTabButtonClick
        Return btn
    End Function

    Private Sub InitializeFilterAndRecoveryFonts()
        If _badgeFont IsNot Nothing Then
            lblRecoveryHeadline.Font = _badgeFont
        End If
    End Sub

    ' ---- Persistence helpers (WindowLayoutStore.ActiveFilters) ----

    Private Sub RestoreFilterStateFromPersisted()
        Dim rawTab As String = ""
        If _persistedFilters.TryGetValue(FilterKeySubTab, rawTab) Then
            _activeSubTab = ProjectWorkspaceState.ParseSubTabKey(rawTab)
        Else
            _activeSubTab = ProjectSubTab.ActiveQueue
        End If

        Dim rawSearch As String = ""
        If _persistedFilters.TryGetValue(FilterKeySearch, rawSearch) Then
            _searchText = If(rawSearch, "").Trim()
        Else
            _searchText = ""
        End If

        Dim rawStatuses As String = ""
        _selectedStatuses.Clear()
        If _persistedFilters.TryGetValue(FilterKeyStatuses, rawStatuses) Then
            For Each st In ProjectWorkspaceState.ParseStatusChipSelection(rawStatuses)
                _selectedStatuses.Add(st)
            Next
        End If
    End Sub

    Private Sub SaveFilterStateToPersisted()
        _persistedFilters(FilterKeySubTab) = ProjectWorkspaceState.FormatSubTabKey(_activeSubTab)

        If String.IsNullOrWhiteSpace(_searchText) Then
            _persistedFilters.Remove(FilterKeySearch)
        Else
            _persistedFilters(FilterKeySearch) = _searchText.Trim()
        End If

        Dim formattedStatuses = ProjectWorkspaceState.FormatStatusChipSelection(_selectedStatuses)
        If formattedStatuses.Length = 0 Then
            _persistedFilters.Remove(FilterKeyStatuses)
        Else
            _persistedFilters(FilterKeyStatuses) = formattedStatuses
        End If
    End Sub

    Private Sub SyncFilterControlsFromState()
        If txtSearch Is Nothing Then Return
        _suppressFilterEvents = True
        Try
            txtSearch.Text = _searchText
            btnClearSearch.Enabled = (_searchText.Length > 0)
            btnClearFilters.Visible = HasActiveSearchOrStatusFilter()
        Finally
            _suppressFilterEvents = False
        End Try
    End Sub

    ' ---- Group expansion policy respecting active filters and sub-tabs ----

    Private Function IsGroupExpandedForCurrentView(group As ProjectPackageGroup) As Boolean
        If group Is Nothing Then Return False
        If HasActiveSearchOrStatusFilter() Then Return True
        If _activeSubTab <> ProjectSubTab.ActiveQueue Then
            Dim saved As Boolean
            If _groupExpandedOverrides.TryGetValue(group.PackageKey, saved) Then
                Return saved
            End If
            Return True
        End If
        Return IsGroupExpanded(group, _groupExpandedOverrides)
    End Function

    ' ---- Sub-tab pills, status chips, and empty state rendering ----

    Private Sub UpdateSubTabBadges(snap As ProjectWorkspaceSnapshot)
        If snap Is Nothing Then Return
        Dim activeCount = snap.GetSubTabCount(ProjectSubTab.ActiveQueue)
        Dim readyCount = snap.GetSubTabCount(ProjectSubTab.ReleaseReady)
        Dim waitCount = snap.GetSubTabCount(ProjectSubTab.WaitingOnOwner)
        Dim blockCount = snap.GetSubTabCount(ProjectSubTab.BlockedExternal)

        SetSubTabPillState(btnTabActiveQueue, "Active Queue", activeCount, ProjectSubTab.ActiveQueue)
        SetSubTabPillState(btnTabReleaseReady, "Release Ready", readyCount, ProjectSubTab.ReleaseReady)
        SetSubTabPillState(btnTabWaitingOwner, "Waiting on Owner", waitCount, ProjectSubTab.WaitingOnOwner)
        SetSubTabPillState(btnTabBlockedExternal, "Blocked/External", blockCount, ProjectSubTab.BlockedExternal)

        If btnOpenRawQueue IsNot Nothing Then
            _tip.SetToolTip(btnOpenRawQueue, $"Open {GetExpectedQueueDisplayPath()} in your default editor")
        End If
    End Sub

    Private Sub SetSubTabPillState(btn As Button, label As String, count As Integer, tab As ProjectSubTab)
        If btn Is Nothing Then Return
        Dim text = $"{label} ({count.ToString(CultureInfo.InvariantCulture)})"
        btn.Text = text
        btn.AccessibleName = text
        Dim isSelected = (_activeSubTab = tab)
        Dim p = ThemeService.Palette
        Dim dark = ThemeService.IsDark
        If isSelected Then
            btn.BackColor = p.Accent
            btn.ForeColor = p.AccentText
            btn.FlatAppearance.BorderColor = p.Accent
            btn.FlatAppearance.MouseOverBackColor = p.AccentHover
            btn.FlatAppearance.MouseDownBackColor = p.AccentHover
            If _badgeFont IsNot Nothing Then btn.Font = _badgeFont
        Else
            btn.BackColor = If(dark, p.ControlFace, p.SurfaceRaised)
            btn.ForeColor = p.TextPrimary
            btn.FlatAppearance.BorderColor = p.Border
            btn.FlatAppearance.MouseOverBackColor = p.ControlHover
            btn.FlatAppearance.MouseDownBackColor = p.ControlPressed
            btn.Font = Me.Font
        End If
    End Sub

    Private Sub RebuildStatusChips(snap As ProjectWorkspaceSnapshot)
        If pnlStatusChipsRow Is Nothing Then Return
        Dim chips = ProjectWorkspaceState.GetAvailableStatusesForSubTab(snap, _activeSubTab, _selectedStatuses)
        pnlStatusChipsRow.SuspendLayout()
        Try
            DisposeStatusChipButtons()

            Dim p = ThemeService.Palette
            Dim dark = ThemeService.IsDark
            Dim insertAt = 1
            For Each item In chips
                Dim stName = item.Status
                Dim stCount = item.Count
                Dim isChecked = _selectedStatuses.Contains(stName)
                Dim chipText = $"{stName} ({stCount.ToString(CultureInfo.InvariantCulture)})"
                Dim chip As New Button With {
                    .Name = "btnChip_" & stName.Replace(" "c, "_"),
                    .Text = chipText,
                    .Tag = stName,
                    .AutoSize = True,
                    .AutoSizeMode = AutoSizeMode.GrowAndShrink,
                    .MinimumSize = New Size(56, 24),
                    .Padding = New Padding(7, 0, 7, 0),
                    .Margin = New Padding(0, 1, 5, 1),
                    .FlatStyle = FlatStyle.Flat,
                    .AccessibleName = $"{stName} status filter ({If(isChecked, "selected", "not selected")})",
                    .AccessibleRole = AccessibleRole.CheckButton
                }
                chip.FlatAppearance.BorderSize = 1
                If isChecked Then
                    chip.BackColor = If(dark, BadgeInfoDarkBack, BadgeInfoLightBack)
                    chip.ForeColor = If(dark, BadgeInfoDarkFore, BadgeInfoLightFore)
                    chip.FlatAppearance.BorderColor = If(dark, BadgeInfoDarkFore, BadgeInfoLightFore)
                    If _badgeFont IsNot Nothing Then chip.Font = _badgeFont
                Else
                    chip.BackColor = If(dark, BadgeNeutralDarkBack, BadgeNeutralLightBack)
                    chip.ForeColor = If(dark, BadgeNeutralDarkFore, BadgeNeutralLightFore)
                    chip.FlatAppearance.BorderColor = p.Border
                End If
                _tip.SetToolTip(chip, $"Toggle '{stName}' status filter (composes with sub-tab and live search)")
                AddHandler chip.Click, AddressOf OnStatusChipClick
                _statusChipButtons.Add(chip)
                pnlStatusChipsRow.Controls.Add(chip)
                pnlStatusChipsRow.Controls.SetChildIndex(chip, insertAt)
                insertAt += 1
            Next

            lblStatusChipsTitle.Visible = (chips.Count > 0)
            btnClearFilters.Visible = HasActiveSearchOrStatusFilter()
            pnlStatusChipsRow.Visible = (chips.Count > 0 OrElse HasActiveSearchOrStatusFilter())
        Finally
            pnlStatusChipsRow.ResumeLayout(True)
        End Try
    End Sub

    Private Sub DisposeStatusChipButtons()
        For Each chip In _statusChipButtons
            RemoveHandler chip.Click, AddressOf OnStatusChipClick
            If pnlStatusChipsRow IsNot Nothing AndAlso pnlStatusChipsRow.Controls.Contains(chip) Then
                pnlStatusChipsRow.Controls.Remove(chip)
            End If
            chip.Dispose()
        Next
        _statusChipButtons.Clear()
    End Sub

    Private Sub UpdateEmptyStateAndSummary(snap As ProjectWorkspaceSnapshot, visibleTicketCount As Integer)
        If snap Is Nothing OrElse pnlEmptyState Is Nothing Then Return
        Dim hasFilter = HasActiveSearchOrStatusFilter()
        If visibleTicketCount = 0 Then
            If hasFilter Then
                lblEmptyState.Text = $"No tickets match the current search or status filters in {GetSubTabDisplayName(_activeSubTab)}."
            Else
                lblEmptyState.Text = $"No tickets in {GetSubTabDisplayName(_activeSubTab)}."
            End If
            btnEmptyClearFilters.Visible = hasFilter
            pnlEmptyState.Visible = True
        Else
            pnlEmptyState.Visible = False
        End If

        Dim h = snap.Header
        Dim tabText = GetSubTabDisplayName(_activeSubTab)
        If hasFilter Then
            lblSubSummary.Text = $"{visibleTicketCount.ToString(CultureInfo.InvariantCulture)} shown in {tabText} | {h.ActiveQueueCount.ToString(CultureInfo.InvariantCulture)} queued | {h.ReleaseReadyCount.ToString(CultureInfo.InvariantCulture)} ready | updated {snap.ReadAt:HH:mm:ss}"
        Else
            lblSubSummary.Text = $"{h.ActiveQueueCount.ToString(CultureInfo.InvariantCulture)} queued | {h.ReleaseReadyCount.ToString(CultureInfo.InvariantCulture)} ready | updated {snap.ReadAt:HH:mm:ss}"
        End If
    End Sub

    Private Shared Function GetSubTabDisplayName(tab As ProjectSubTab) As String
        Select Case tab
            Case ProjectSubTab.ReleaseReady : Return "Release Ready"
            Case ProjectSubTab.WaitingOnOwner : Return "Waiting on Owner"
            Case ProjectSubTab.BlockedExternal : Return "Blocked/External"
            Case Else : Return "Active Queue"
        End Select
    End Function

    ' ---- Filter event handlers ----

    Private Sub OnSubTabButtonClick(sender As Object, e As EventArgs)
        Dim btn = TryCast(sender, Button)
        If btn Is Nothing OrElse btn.Tag Is Nothing Then Return
        If TypeOf btn.Tag Is ProjectSubTab Then
            SetActiveSubTab(CType(btn.Tag, ProjectSubTab))
        End If
    End Sub

    Private Sub OnSearchTextChanged(sender As Object, e As EventArgs)
        If _suppressFilterEvents Then Return
        _searchText = If(txtSearch.Text, "").Trim()
        btnClearSearch.Enabled = (_searchText.Length > 0)
        SaveFilterStateToPersisted()
        If _lastSnapshot IsNot Nothing AndAlso Not IsDisposed Then
            RebuildStatusChips(_lastSnapshot)
            RenderQueueGrid(_lastSnapshot)
        End If
    End Sub

    Private Sub OnSearchKeyDown(sender As Object, e As KeyEventArgs)
        If e.KeyCode = Keys.Escape AndAlso txtSearch.TextLength > 0 Then
            txtSearch.Clear()
            e.Handled = True
            e.SuppressKeyPress = True
        End If
    End Sub

    Private Sub OnClearSearchClick(sender As Object, e As EventArgs)
        If txtSearch Is Nothing Then Return
        txtSearch.Clear()
        txtSearch.Focus()
    End Sub

    Private Sub OnStatusChipClick(sender As Object, e As EventArgs)
        Dim btn = TryCast(sender, Button)
        Dim stName = TryCast(btn?.Tag, String)
        If String.IsNullOrWhiteSpace(stName) Then Return
        If _selectedStatuses.Contains(stName) Then
            _selectedStatuses.Remove(stName)
        Else
            _selectedStatuses.Add(stName)
        End If
        SaveFilterStateToPersisted()
        If _lastSnapshot IsNot Nothing AndAlso Not IsDisposed Then
            RebuildStatusChips(_lastSnapshot)
            RenderQueueGrid(_lastSnapshot)
        End If
    End Sub

    Private Sub OnClearFiltersClick(sender As Object, e As EventArgs)
        _searchText = ""
        _selectedStatuses.Clear()
        SyncFilterControlsFromState()
        SaveFilterStateToPersisted()
        If _lastSnapshot IsNot Nothing AndAlso Not IsDisposed Then
            RebuildStatusChips(_lastSnapshot)
            RenderQueueGrid(_lastSnapshot)
        End If
    End Sub

    Private Sub FocusSearchBox()
        If txtSearch Is Nothing OrElse IsDisposed Then Return
        txtSearch.Focus()
        txtSearch.SelectAll()
    End Sub

    ' ---- Raw queue escape hatch ----

    Private Function GetExpectedQueueDisplayPath() As String
        If _lastSnapshot IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(_lastSnapshot.QueueFilePath) Then
            Return _lastSnapshot.QueueFilePath
        End If
        If _repo IsNot Nothing Then
            Dim resolved = PortfolioState.GetTicketQueuePath(_repo)
            If Not String.IsNullOrWhiteSpace(resolved) Then Return resolved
        End If
        Return "PLAN/RELEASE_QUEUE.md"
    End Function

    Private Sub OnOpenRawQueueClick(sender As Object, e As EventArgs)
        OpenRawQueueFileInternal()
    End Sub

    Private Sub OpenRawQueueFileInternal()
        Dim queuePath = GetExpectedQueueDisplayPath()
        If Not String.IsNullOrWhiteSpace(queuePath) AndAlso File.Exists(queuePath) Then
            If _callbacks.OpenRawQueueFile IsNot Nothing AndAlso _repo IsNot Nothing Then
                _callbacks.OpenRawQueueFile.Invoke(_repo)
                Return
            End If
            Dim err = PqCli.OpenFileWithDefaultApp(queuePath)
            If err IsNot Nothing Then
                ShowNoticeBanner($"Cannot open raw queue file '{queuePath}': {err}", isWarning:=True)
                _callbacks.LogMessage?.Invoke($"Cannot open {queuePath}: {err}")
            End If
            Return
        End If

        ' File is missing: surface recovery banner and show a calm inline notice instead of failing silently.
        _dismissedBannerSignature = ""
        If _lastSnapshot IsNot Nothing Then
            UpdateRecoveryBanner(_lastSnapshot)
        End If
        ShowNoticeBanner($"No raw queue file exists yet at '{queuePath}'. Use Seed Queue.. to create it from the ledger.", isWarning:=True)
        _callbacks.LogMessage?.Invoke($"Ticket queue file missing for '{_repoKey}': {queuePath}")

        Dim parentDir = If(Not String.IsNullOrWhiteSpace(queuePath), Path.GetDirectoryName(queuePath), "")
        If Not String.IsNullOrWhiteSpace(parentDir) AndAlso Directory.Exists(parentDir) Then
            Dim openErr = PqCli.OpenFolder(parentDir)
            If openErr IsNot Nothing Then
                _callbacks.LogMessage?.Invoke($"Cannot open folder {parentDir}: {openErr}")
            End If
        End If
    End Sub

    ' ---- Stamp-gated validation via release-queue.ps1 -Validate -Json ----

    Private Function BuildValidationStamp(snap As ProjectWorkspaceSnapshot) As String
        If snap Is Nothing Then Return "none"
        Dim paths = PortfolioState.GetProjectProfilePaths(snap.RepoPath)
        Dim existsBit = If(snap.QueueFileExists, "1", "0")
        Return $"{existsBit}|q={PortfolioState.GetFileStamp(snap.QueueFilePath)}|j={PortfolioState.GetFileStamp(paths.Journal)}"
    End Function

    Private Sub TriggerValidationIfNeeded(snap As ProjectWorkspaceSnapshot)
        If snap Is Nothing OrElse IsDisposed OrElse _repo Is Nothing OrElse String.IsNullOrWhiteSpace(_repo.Path) Then Return
        Dim valStamp = BuildValidationStamp(snap)
        If String.Equals(valStamp, _lastValidatedQueueStamp, StringComparison.Ordinal) Then Return
        If _isValidatingQueue Then
            _pendingValidation = True
            Return
        End If
        ValidateQueueAsync(_repo.Path, valStamp)
    End Sub

    Private Async Sub ValidateQueueAsync(repoPath As String, valStamp As String)
        If IsDisposed OrElse String.IsNullOrWhiteSpace(repoPath) Then Return
        _isValidatingQueue = True
        _pendingValidation = False
        Try
            Dim res = Await PqCli.RunReleaseQueueAsync(repoPath, "-Validate", "-Json")
            If IsDisposed Then Return
            _lastValidationResult = ProjectWorkspaceState.ParseReleaseQueueValidationJson(res.Output, res.ExitCode, res.ErrorOutput)
            _lastValidatedQueueStamp = valStamp
            If _lastSnapshot IsNot Nothing Then
                UpdateRecoveryBanner(_lastSnapshot)
            End If
        Catch ex As Exception
            If IsDisposed Then Return
            _lastValidationResult = New QueueValidationResult With {
                .Ok = False,
                .Status = "error",
                .ExitCode = -1,
                .ErrorMessage = $"Could not run queue validation: {ex.Message}"
            }
            If _lastSnapshot IsNot Nothing Then
                UpdateRecoveryBanner(_lastSnapshot)
            End If
        Finally
            _isValidatingQueue = False
            If Not IsDisposed AndAlso _pendingValidation AndAlso _lastSnapshot IsNot Nothing Then
                _pendingValidation = False
                TriggerValidationIfNeeded(_lastSnapshot)
            End If
        End Try
    End Sub

    Private Sub UpdateRecoveryBanner(snap As ProjectWorkspaceSnapshot)
        If pnlRecoveryBanner Is Nothing OrElse snap Is Nothing OrElse IsDisposed Then Return
        Dim summary = ProjectWorkspaceState.BuildValidationBannerSummary(snap, _lastValidationResult)
        If Not summary.Visible Then
            _currentBannerSignature = ""
            pnlRecoveryBanner.Visible = False
            Return
        End If

        _currentBannerSignature = summary.Signature
        If String.Equals(_dismissedBannerSignature, _currentBannerSignature, StringComparison.Ordinal) Then
            pnlRecoveryBanner.Visible = False
            Return
        End If

        lblRecoveryHeadline.Text = summary.Headline
        Dim allLines = summary.Details.Split({vbCrLf, vbLf}, StringSplitOptions.None)
        If allLines.Length > MaxInlineRecoveryLines Then
            Dim headLines = allLines.Take(MaxInlineRecoveryLines).ToList()
            Dim extra = allLines.Length - MaxInlineRecoveryLines
            headLines.Add($"(+{extra.ToString(CultureInfo.InvariantCulture)} more line(s) - hover for full list)")
            lblRecoveryDetails.Text = String.Join(Environment.NewLine, headLines)
        Else
            lblRecoveryDetails.Text = summary.Details
        End If
        _tip.SetToolTip(lblRecoveryDetails, summary.Details)
        _tip.SetToolTip(lblRecoveryHeadline, summary.Details)

        btnRecoverReconcile.Visible = snap.QueueFileExists
        btnRecoverReconcile.Enabled = (Not _isRecoveryBusy AndAlso snap.QueueFileExists)
        btnRecoverSeed.Enabled = Not _isRecoveryBusy
        btnRecoverOpenRaw.Enabled = Not _isRecoveryBusy
        btnRecoverDismiss.Enabled = Not _isRecoveryBusy

        ApplyRecoveryBannerColors()
        pnlRecoveryBanner.Visible = True
    End Sub

    ' ---- Recovery actions ----

    Private Sub SetRecoveryBusy(busy As Boolean)
        _isRecoveryBusy = busy
        If IsDisposed Then Return
        btnRecoverReconcile.Enabled = (Not busy AndAlso _lastSnapshot IsNot Nothing AndAlso _lastSnapshot.QueueFileExists)
        btnRecoverSeed.Enabled = Not busy
        btnRecoverOpenRaw.Enabled = Not busy
        btnRecoverDismiss.Enabled = Not busy
    End Sub

    Private Async Sub OnRecoverReconcileClick(sender As Object, e As EventArgs)
        If _isRecoveryBusy OrElse IsDisposed OrElse _repo Is Nothing Then Return
        SetRecoveryBusy(True)
        ShowNoticeBanner("Reconciling queue with catalog..", isWarning:=False)
        Try
            Dim res = Await PqCli.RunReleaseQueueAsync(_repo.Path, "-Reconcile")
            If IsDisposed Then Return
            If res.Success Then
                Dim msg = If(Not String.IsNullOrWhiteSpace(res.Output), res.Output.Trim(), "Queue reconciled with catalog.")
                ShowNoticeBanner(msg, isWarning:=False)
                _callbacks.LogMessage?.Invoke($"[{_repoKey}] {msg}")
                _lastValidatedQueueStamp = ""
                _dismissedBannerSignature = ""
                _lastValidationResult = Nothing
                RefreshWorkspaceAsync(force:=True)
                _callbacks.RequestPortfolioRefresh?.Invoke()
            Else
                Dim err = If(Not String.IsNullOrWhiteSpace(res.Message), res.Message, $"Reconcile exited with code {res.ExitCode.ToString(CultureInfo.InvariantCulture)}.")
                ShowNoticeBanner($"Reconcile failed: {err}", isWarning:=True)
                _callbacks.LogMessage?.Invoke($"[{_repoKey}] Reconcile failed: {err}")
            End If
        Catch ex As Exception
            If IsDisposed Then Return
            ShowNoticeBanner($"Reconcile failed: {ex.Message}", isWarning:=True)
            _callbacks.LogMessage?.Invoke($"[{_repoKey}] Reconcile failed: {ex.Message}")
        Finally
            If Not IsDisposed Then SetRecoveryBusy(False)
        End Try
    End Sub

    Private Async Sub OnRecoverSeedClick(sender As Object, e As EventArgs)
        If _isRecoveryBusy OrElse IsDisposed OrElse _repo Is Nothing OrElse _lastSnapshot Is Nothing Then Return
        Dim summary = ProjectWorkspaceState.BuildValidationBannerSummary(_lastSnapshot, _lastValidationResult)
        Dim chosen = PromptSeedQueueRelease(summary.SuggestedRelease)
        If Not chosen.Accepted Then Return

        SetRecoveryBusy(True)
        ShowNoticeBanner($"Seeding queue for release {chosen.ReleaseNumber.ToString(CultureInfo.InvariantCulture)}..", isWarning:=False)
        Try
            Dim queuePath = _lastSnapshot.QueueFilePath
            If Not String.IsNullOrWhiteSpace(queuePath) AndAlso Not File.Exists(queuePath) Then
                Dim queueDir = Path.GetDirectoryName(queuePath)
                If Not String.IsNullOrWhiteSpace(queueDir) AndAlso Not Directory.Exists(queueDir) Then
                    FileDoCli.CreateDirectory(queueDir, permanent:=True)
                End If
                Dim skeleton = ProjectWorkspaceState.BuildInitialReleaseQueueSkeleton(chosen.ReleaseNumber)
                FileDoCli.WriteAllText(queuePath, skeleton, replace:=False)
            End If

            Dim args As New List(Of String) From {
                "-Seed",
                "-Release", chosen.ReleaseNumber.ToString(CultureInfo.InvariantCulture)
            }
            If Not String.IsNullOrWhiteSpace(chosen.SinceText) Then
                args.Add("-Since")
                args.Add(chosen.SinceText.Trim())
            End If
            args.Add("-Apply")

            Dim res = Await PqCli.RunReleaseQueueAsync(_repo.Path, args.ToArray())
            If IsDisposed Then Return
            If res.Success Then
                Dim msg = $"Seeded queue for release {chosen.ReleaseNumber.ToString(CultureInfo.InvariantCulture)}."
                If Not String.IsNullOrWhiteSpace(res.Output) Then
                    Dim lastLine = res.Output.Trim().Split({vbCrLf, vbLf}, StringSplitOptions.RemoveEmptyEntries).LastOrDefault()
                    If Not String.IsNullOrWhiteSpace(lastLine) Then msg = lastLine.Trim()
                End If
                ShowNoticeBanner(msg, isWarning:=False)
                _callbacks.LogMessage?.Invoke($"[{_repoKey}] {msg}")
                _lastValidatedQueueStamp = ""
                _dismissedBannerSignature = ""
                _lastValidationResult = Nothing
                RefreshWorkspaceAsync(force:=True)
                _callbacks.RequestPortfolioRefresh?.Invoke()
            Else
                Dim err = If(Not String.IsNullOrWhiteSpace(res.Message), res.Message, $"Seed exited with code {res.ExitCode.ToString(CultureInfo.InvariantCulture)}.")
                ShowNoticeBanner($"Seed failed: {err}", isWarning:=True)
                _callbacks.LogMessage?.Invoke($"[{_repoKey}] Seed failed: {err}")
            End If
        Catch ex As Exception
            If IsDisposed Then Return
            ShowNoticeBanner($"Seed failed: {ex.Message}", isWarning:=True)
            _callbacks.LogMessage?.Invoke($"[{_repoKey}] Seed failed: {ex.Message}")
        Finally
            If Not IsDisposed Then SetRecoveryBusy(False)
        End Try
    End Sub

    Private Sub OnRecoverDismissClick(sender As Object, e As EventArgs)
        _dismissedBannerSignature = _currentBannerSignature
        pnlRecoveryBanner.Visible = False
    End Sub

    Private Function PromptSeedQueueRelease(suggestedRelease As Integer) As (Accepted As Boolean, ReleaseNumber As Integer, SinceText As String)
        Dim defaultRel = Math.Max(1, suggestedRelease)
        Using dlg As New Form()
            dlg.SuspendLayout()
            dlg.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
            dlg.AutoScaleMode = AutoScaleMode.Font
            dlg.Text = $"Seed Queue - {_repoKey}"
            dlg.ClientSize = New Size(440, 220)
            dlg.MinimumSize = New Size(420, 230)
            dlg.FormBorderStyle = FormBorderStyle.Sizable
            dlg.MaximizeBox = True
            dlg.MinimizeBox = True
            dlg.StartPosition = FormStartPosition.CenterParent
            dlg.Font = Me.Font

            Dim tbl As New TableLayoutPanel With {
                .Name = "tblSeedPrompt",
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
                .Name = "lblSeedIntro",
                .Text = "Choose the release package number to assign unscheduled ready tickets and initialize the queue file from the ledger.",
                .AutoSize = True,
                .UseMnemonic = False,
                .Dock = DockStyle.Fill,
                .Margin = New Padding(0, 0, 0, 10)
            }

            Dim lblRel As New Label With {
                .Name = "lblSeedRelease",
                .Text = "&Release number:",
                .AutoSize = True,
                .Margin = New Padding(0, 5, 8, 6)
            }

            Dim numRel As New NumericUpDown With {
                .Name = "numSeedRelease",
                .Minimum = 1,
                .Maximum = 99999,
                .Value = Math.Min(99999, defaultRel),
                .Width = 110,
                .Margin = New Padding(0, 2, 0, 6),
                .AccessibleName = "Release number for seeding queue"
            }

            Dim lblSince As New Label With {
                .Name = "lblSeedSince",
                .Text = "&Since (optional):",
                .AutoSize = True,
                .Margin = New Padding(0, 5, 8, 4)
            }

            Dim txtSince As New TextBox With {
                .Name = "txtSeedSince",
                .Dock = DockStyle.Top,
                .PlaceholderText = "yyyy-MM-dd HH:mm (leave blank for all)",
                .Margin = New Padding(0, 2, 0, 4),
                .AccessibleName = "Optional start timestamp for seeding"
            }

            Dim pnlBtns As New FlowLayoutPanel With {
                .Name = "pnlSeedButtons",
                .Dock = DockStyle.Fill,
                .FlowDirection = FlowDirection.RightToLeft,
                .AutoSize = True,
                .AutoSizeMode = AutoSizeMode.GrowAndShrink,
                .WrapContents = False,
                .Margin = New Padding(0, 10, 0, 0)
            }

            Dim btnCancel As New Button With {
                .Name = "btnSeedCancel",
                .Text = "Cancel",
                .DialogResult = DialogResult.Cancel,
                .AutoSize = True,
                .AutoSizeMode = AutoSizeMode.GrowAndShrink,
                .MinimumSize = New Size(80, 28),
                .Padding = New Padding(8, 0, 8, 0)
            }

            Dim btnOk As New Button With {
                .Name = "btnSeedOk",
                .Text = "Seed Queue",
                .DialogResult = DialogResult.OK,
                .AutoSize = True,
                .AutoSizeMode = AutoSizeMode.GrowAndShrink,
                .MinimumSize = New Size(98, 28),
                .Padding = New Padding(10, 0, 10, 0),
                .Margin = New Padding(0, 0, 6, 0)
            }

            pnlBtns.Controls.Add(btnCancel)
            pnlBtns.Controls.Add(btnOk)

            tbl.Controls.Add(lblIntro, 0, 0)
            tbl.SetColumnSpan(lblIntro, 2)
            tbl.Controls.Add(lblRel, 0, 1)
            tbl.Controls.Add(numRel, 1, 1)
            tbl.Controls.Add(lblSince, 0, 2)
            tbl.Controls.Add(txtSince, 1, 2)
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
                Return (True, CInt(numRel.Value), If(txtSince.Text, "").Trim())
            End If
            Return (False, defaultRel, "")
        End Using
    End Function

    ' ---- Theme & disposal ----

    Private Sub ApplyFiltersAndRecoveryTheme()
        Dim p = ThemeService.Palette
        If pnlFilterBar IsNot Nothing Then pnlFilterBar.BackColor = p.SurfaceRaised
        If pnlSubTabRow IsNot Nothing Then pnlSubTabRow.BackColor = p.SurfaceRaised
        If pnlStatusChipsRow IsNot Nothing Then pnlStatusChipsRow.BackColor = p.SurfaceRaised
        If lblSearch IsNot Nothing Then lblSearch.ForeColor = p.TextPrimary
        If lblStatusChipsTitle IsNot Nothing Then lblStatusChipsTitle.ForeColor = p.TextMuted
        If pnlEmptyState IsNot Nothing Then pnlEmptyState.BackColor = p.WindowBackground
        If lblEmptyState IsNot Nothing Then lblEmptyState.ForeColor = p.TextMuted

        ApplyRecoveryBannerColors()
        If _lastSnapshot IsNot Nothing Then
            UpdateSubTabBadges(_lastSnapshot)
            RebuildStatusChips(_lastSnapshot)
            UpdateRecoveryBanner(_lastSnapshot)
        End If
    End Sub

    Private Sub ApplyRecoveryBannerColors()
        If pnlRecoveryBanner Is Nothing Then Return
        Dim dark = ThemeService.IsDark
        Dim backColor = If(dark, MainForm.HeldDarkBack, MainForm.HeldLightBack)
        Dim foreColor = If(dark, MainForm.HeldDarkFore, MainForm.HeldLightFore)
        pnlRecoveryBanner.BackColor = backColor
        If pnlRecoveryActions IsNot Nothing Then pnlRecoveryActions.BackColor = backColor
        If lblRecoveryHeadline IsNot Nothing Then lblRecoveryHeadline.ForeColor = foreColor
        If lblRecoveryDetails IsNot Nothing Then lblRecoveryDetails.ForeColor = foreColor
    End Sub

    Private Sub DisposeFiltersAndRecoveryResources()
        DisposeStatusChipButtons()
    End Sub
End Class
