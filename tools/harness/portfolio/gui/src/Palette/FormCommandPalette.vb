Option Explicit On
Option Strict On

Imports System.Globalization

''' <summary>
''' Host execution callbacks and service overrides supplied to FormCommandPalette.
''' Every member is optional so the palette can run standalone or wired into MainForm (CANONR-1005).
''' </summary>
Public Class PaletteExecutionCallbacks
    Public Property IndexService As PaletteIndexService = Nothing
    Public Property SkillCatalog As SkillCatalogService = Nothing
    Public Property SkillLauncher As SkillLaunchService = Nothing
    Public Property PortfolioRoot As String = Nothing
    Public Property DefaultRepoKey As String = ""
    Public Property DefaultTicketId As String = ""
    Public Property OnExecuteItem As Func(Of IWin32Window, PaletteItem, Boolean) = Nothing
    Public Property OpenProject As Action(Of String) = Nothing
    Public Property OpenTicket As Action(Of String, String) = Nothing
    Public Property FocusWindow As Action(Of String) = Nothing
    Public Property RestorePreset As Action(Of String) = Nothing
    Public Property ExecutePortfolioAction As Action(Of String) = Nothing
    Public Property RunBuildScript As Func(Of IWin32Window, PaletteItem, Boolean) = Nothing
    Public Property OpenSkillCard As Func(Of IWin32Window, SkillDescriptor, String, String, SkillLaunchOutcome) = Nothing
End Class

''' <summary>
''' Row model displayed inside the Command Palette ListBox (non-selectable section headers or command entries).
''' </summary>
Public NotInheritable Class PaletteRowEntry
    Public Property IsHeader As Boolean = False
    Public Property HeaderTitle As String = ""
    Public Property Result As PaletteSearchResult = Nothing

    Public ReadOnly Property Item As PaletteItem
        Get
            If Result Is Nothing Then Return Nothing
            Return Result.Item
        End Get
    End Property

    Public Shared Function CreateHeader(title As String) As PaletteRowEntry
        Return New PaletteRowEntry With {
            .IsHeader = True,
            .HeaderTitle = If(title, "").Trim()
        }
    End Function

    Public Shared Function CreateItem(result As PaletteSearchResult) As PaletteRowEntry
        Return New PaletteRowEntry With {
            .IsHeader = False,
            .Result = result
        }
    End Function

    Public Overrides Function ToString() As String
        If IsHeader Then Return HeaderTitle
        If Item Is Nothing Then Return ""
        Return Item.ToString()
    End Function
End Class

''' <summary>
''' Keyboard-first centered Command Palette overlay for PQShell (CANONR-0934 / CANONR-1004).
''' Supports fuzzy search, inline microphone voice hook, Include Archived toggle (Alt+A, off by default),
''' Pinned Favorites + Recent (last 15) empty-query view, 7-category grouping, keyboard header-skipping
''' navigation, muted WCAG AA unavailable rows, and explicit confirmation cards for destructive actions.
''' </summary>
Public Class FormCommandPalette
    Inherits Form

    ' WCAG AA (>= 4.5:1) Light & Dark color tokens
    Public Shared ReadOnly HeaderLightFore As Color = Color.FromArgb(66, 74, 83)
    Public Shared ReadOnly HeaderLightBack As Color = Color.FromArgb(240, 243, 246)
    Public Shared ReadOnly HeaderDarkFore As Color = Color.FromArgb(186, 196, 208)
    Public Shared ReadOnly HeaderDarkBack As Color = Color.FromArgb(33, 38, 45)

    Public Shared ReadOnly MutedLightFore As Color = Color.FromArgb(82, 90, 100)
    Public Shared ReadOnly MutedLightBack As Color = Color.FromArgb(248, 249, 250)
    Public Shared ReadOnly MutedDarkFore As Color = Color.FromArgb(176, 185, 196)
    Public Shared ReadOnly MutedDarkBack As Color = Color.FromArgb(26, 31, 38)

    Public Shared ReadOnly PinBadgeLightFore As Color = Color.FromArgb(9, 82, 176)
    Public Shared ReadOnly PinBadgeLightBack As Color = Color.FromArgb(226, 240, 255)
    Public Shared ReadOnly PinBadgeDarkFore As Color = Color.FromArgb(168, 212, 255)
    Public Shared ReadOnly PinBadgeDarkBack As Color = Color.FromArgb(24, 54, 92)

    Public Shared ReadOnly RecentBadgeLightFore As Color = Color.FromArgb(66, 74, 83)
    Public Shared ReadOnly RecentBadgeLightBack As Color = Color.FromArgb(234, 238, 242)
    Public Shared ReadOnly RecentBadgeDarkFore As Color = Color.FromArgb(196, 204, 214)
    Public Shared ReadOnly RecentBadgeDarkBack As Color = Color.FromArgb(46, 52, 62)

    Public Shared ReadOnly DangerBannerLightFore As Color = Color.FromArgb(156, 20, 32)
    Public Shared ReadOnly DangerBannerLightBack As Color = Color.FromArgb(255, 236, 238)
    Public Shared ReadOnly DangerBannerDarkFore As Color = Color.FromArgb(255, 198, 202)
    Public Shared ReadOnly DangerBannerDarkBack As Color = Color.FromArgb(92, 22, 30)

    Public Shared ReadOnly WarnBannerLightFore As Color = Color.FromArgb(124, 68, 0)
    Public Shared ReadOnly WarnBannerLightBack As Color = Color.FromArgb(255, 244, 214)
    Public Shared ReadOnly WarnBannerDarkFore As Color = Color.FromArgb(255, 224, 150)
    Public Shared ReadOnly WarnBannerDarkBack As Color = Color.FromArgb(78, 52, 10)

    Public Const PinnedHeaderLabel As String = "Pinned Favorites"
    Public Const RecentHeaderLabel As String = "Recent (last 15)"
    Private Const HeaderRowHeight As Integer = 28
    Private Const ItemRowHeight As Integer = 48
    Private Const PageJumpCount As Integer = 6

    Private ReadOnly _callbacks As PaletteExecutionCallbacks
    Private ReadOnly _indexService As PaletteIndexService
    Private ReadOnly _skillCatalog As SkillCatalogService
    Private ReadOnly _skillLauncher As SkillLaunchService
    Private ReadOnly _portfolioRoot As String

    Private _currentIndex As New List(Of PaletteItem)()
    Private _currentState As New PaletteStateData()
    Private _rows As New List(Of PaletteRowEntry)()
    Private _indexLoadedForArchived As Boolean = False
    Private _suppressSelectionEvents As Boolean = False
    Private _voiceInFlight As Boolean = False
    Private _themeSubscribed As Boolean = False
    Private _voiceHooksSubscribed As Boolean = False

    Private _headerFont As Font
    Private _titleFont As Font
    Private _subtitleFont As Font
    Private _badgeFont As Font
    Private _tip As ToolTip

    Private tblRoot As TableLayoutPanel
    Private tblSearch As TableLayoutPanel
    Private txtSearch As TextBox
    Private btnVoice As Button
    Private btnDictate As Button
    Private chkIncludeArchived As CheckBox
    Private pnlNotice As Panel
    Private lblNotice As Label
    Private lstResults As ListBox
    Private pnlFooter As TableLayoutPanel
    Private pnlFooterLeft As FlowLayoutPanel
    Private pnlFooterRight As FlowLayoutPanel
    Private btnPin As Button
    Private lblShortcutHint As Label
    Private btnRun As Button
    Private btnClose As Button

    Public Property ExecutedItem As PaletteItem = Nothing
    Public Property LastSkillOutcome As SkillLaunchOutcome = Nothing

    Public Event ItemExecuted As EventHandler(Of PaletteItem)

    Public Sub New(Optional callbacks As PaletteExecutionCallbacks = Nothing)
        _callbacks = If(callbacks, New PaletteExecutionCallbacks())
        _indexService = If(_callbacks.IndexService, New PaletteIndexService())
        _skillCatalog = If(_callbacks.SkillCatalog, SkillCatalogService.DefaultInstance)
        _skillLauncher = If(_callbacks.SkillLauncher, New SkillLaunchService())
        _portfolioRoot = _callbacks.PortfolioRoot

        InitializeComponent()
    End Sub

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        Me.Text = "Command Palette"
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(760, 560)
        Me.MinimumSize = New Size(560, 420)
        Me.FormBorderStyle = FormBorderStyle.Sizable
        Me.MaximizeBox = True
        Me.MinimizeBox = True
        Me.ShowInTaskbar = False
        Me.StartPosition = FormStartPosition.CenterParent
        Me.Font = New Font("Segoe UI", 9.0F)
        Me.KeyPreview = True

        _headerFont = New Font("Segoe UI", 8.5F, FontStyle.Bold)
        _titleFont = New Font("Segoe UI", 9.5F, FontStyle.Bold)
        _subtitleFont = New Font("Segoe UI", 8.5F, FontStyle.Regular)
        _badgeFont = New Font("Segoe UI", 7.5F, FontStyle.Bold)
        _tip = New ToolTip()

        tblRoot = New TableLayoutPanel With {
            .Name = "tblRoot",
            .Dock = DockStyle.Fill,
            .ColumnCount = 1,
            .RowCount = 4,
            .Padding = New Padding(12, 10, 12, 10)
        }
        tblRoot.SuspendLayout()
        tblRoot.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblRoot.RowStyles.Add(New RowStyle(SizeType.AutoSize))        ' 0: Search bar
        tblRoot.RowStyles.Add(New RowStyle(SizeType.AutoSize))        ' 1: Notice banner
        tblRoot.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F)) ' 2: Results list
        tblRoot.RowStyles.Add(New RowStyle(SizeType.AutoSize))        ' 3: Footer bar

        ' Row 0: Search strip with instant input, inline microphone button, and Include Archived toggle
        tblSearch = New TableLayoutPanel With {
            .Name = "tblSearch",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .ColumnCount = 4,
            .RowCount = 1,
            .Margin = New Padding(0, 0, 0, 8)
        }
        tblSearch.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblSearch.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblSearch.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblSearch.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblSearch.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        txtSearch = New TextBox With {
            .Name = "txtSearch",
            .Dock = DockStyle.Fill,
            .Font = New Font("Segoe UI", 10.5F),
            .PlaceholderText = "Search projects, tickets, actions, skills, scripts, windows..",
            .Margin = New Padding(0, 1, 8, 1),
            .AccessibleName = "Command palette search query"
        }
        AddHandler txtSearch.TextChanged, AddressOf OnSearchTextChanged

        btnVoice = New Button With {
            .Name = "btnVoice",
            .Text = "Mic",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(56, 30),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 6, 0),
            .AccessibleName = "Search by voice or dictate a task"
        }
        AddHandler btnVoice.Click, AddressOf OnVoiceButtonClick

        btnDictate = New Button With {
            .Name = "btnDictate",
            .Text = "Dictate Task",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 30),
            .Padding = New Padding(8, 0, 8, 0),
            .Margin = New Padding(0, 0, 8, 0),
            .Visible = False,
            .AccessibleName = "Dictate a new task by voice"
        }
        AddHandler btnDictate.Click, AddressOf OnDictateButtonClick

        chkIncludeArchived = New CheckBox With {
            .Name = "chkIncludeArchived",
            .Text = "Include &Archived",
            .AutoSize = True,
            .Checked = False,
            .Anchor = AnchorStyles.Right,
            .Margin = New Padding(2, 4, 0, 2),
            .AccessibleName = "Include archived tickets (Alt+A)"
        }
        _tip.SetToolTip(chkIncludeArchived, "Toggle archived ticket history (Alt+A). Off by default.")
        AddHandler chkIncludeArchived.CheckedChanged, AddressOf OnIncludeArchivedChanged

        tblSearch.Controls.Add(txtSearch, 0, 0)
        tblSearch.Controls.Add(btnVoice, 1, 0)
        tblSearch.Controls.Add(btnDictate, 2, 0)
        tblSearch.Controls.Add(chkIncludeArchived, 3, 0)

        ' Row 1: Inline honest feedback / refusal banner
        pnlNotice = New Panel With {
            .Name = "pnlNotice",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .Padding = New Padding(10, 6, 10, 6),
            .Margin = New Padding(0, 0, 0, 8),
            .Visible = False
        }
        lblNotice = New Label With {
            .Name = "lblNotice",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .UseMnemonic = False,
            .AccessibleName = "Command palette notice"
        }
        pnlNotice.Controls.Add(lblNotice)

        ' Row 2: Owner-drawn grouped results list
        lstResults = New ListBox With {
            .Name = "lstResults",
            .Dock = DockStyle.Fill,
            .DrawMode = DrawMode.OwnerDrawVariable,
            .IntegralHeight = False,
            .BorderStyle = BorderStyle.FixedSingle,
            .Margin = New Padding(0, 0, 0, 8),
            .AccessibleName = "Command palette results"
        }
        ThemeService.EnableDoubleBuffering(lstResults)
        AddHandler lstResults.MeasureItem, AddressOf OnResultsMeasureItem
        AddHandler lstResults.DrawItem, AddressOf OnResultsDrawItem
        AddHandler lstResults.SelectedIndexChanged, AddressOf OnResultsSelectedIndexChanged
        AddHandler lstResults.DoubleClick, AddressOf OnResultsDoubleClick

        ' Row 3: Footer bar with Pin toggle, keyboard legend, Run and Close
        pnlFooter = New TableLayoutPanel With {
            .Name = "pnlFooter",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .ColumnCount = 2,
            .RowCount = 1,
            .Margin = Padding.Empty
        }
        pnlFooter.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlFooter.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        pnlFooter.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        pnlFooterLeft = New FlowLayoutPanel With {
            .Name = "pnlFooterLeft",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .WrapContents = True,
            .FlowDirection = FlowDirection.LeftToRight,
            .Margin = Padding.Empty,
            .Padding = Padding.Empty
        }

        btnPin = New Button With {
            .Name = "btnPin",
            .Text = "&Pin (Ctrl+P)",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 28),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 10, 0),
            .Enabled = False,
            .AccessibleName = "Pin or unpin selected favorite (Ctrl+P)"
        }
        _tip.SetToolTip(btnPin, "Keep this item in Pinned Favorites across restarts (Ctrl+P).")
        AddHandler btnPin.Click, AddressOf OnPinButtonClick

        lblShortcutHint = New Label With {
            .Name = "lblShortcutHint",
            .Text = "Up/Down navigate - Enter run - Ctrl+P pin - Alt+A archived - Esc close",
            .AutoSize = True,
            .Anchor = AnchorStyles.Left,
            .Margin = New Padding(0, 6, 8, 2),
            .UseMnemonic = False
        }
        pnlFooterLeft.Controls.AddRange({btnPin, lblShortcutHint})

        pnlFooterRight = New FlowLayoutPanel With {
            .Name = "pnlFooterRight",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .WrapContents = False,
            .FlowDirection = FlowDirection.RightToLeft,
            .Margin = Padding.Empty,
            .Padding = Padding.Empty
        }

        btnClose = New Button With {
            .Name = "btnClose",
            .Text = "Close",
            .DialogResult = DialogResult.Cancel,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(74, 28),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 0, 0),
            .AccessibleName = "Close command palette"
        }
        AddHandler btnClose.Click, AddressOf OnCloseButtonClick

        btnRun = New Button With {
            .Name = "btnRun",
            .Text = "&Run",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(74, 28),
            .Padding = New Padding(10, 0, 10, 0),
            .Margin = New Padding(0, 0, 8, 0),
            .Enabled = False,
            .AccessibleName = "Run selected palette item"
        }
        AddHandler btnRun.Click, AddressOf OnRunButtonClick

        pnlFooterRight.Controls.AddRange({btnClose, btnRun})

        pnlFooter.Controls.Add(pnlFooterLeft, 0, 0)
        pnlFooter.Controls.Add(pnlFooterRight, 1, 0)

        tblRoot.Controls.Add(tblSearch, 0, 0)
        tblRoot.Controls.Add(pnlNotice, 0, 1)
        tblRoot.Controls.Add(lstResults, 0, 2)
        tblRoot.Controls.Add(pnlFooter, 0, 3)

        Me.Controls.Add(tblRoot)
        Me.CancelButton = btnClose
        tblRoot.ResumeLayout(False)
        tblRoot.PerformLayout()
        Me.ResumeLayout(False)
        Me.PerformLayout()
    End Sub

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)
        CenterOverOwnerAndClamp()

        If Not _themeSubscribed Then
            AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
            _themeSubscribed = True
        End If
        If Not _voiceHooksSubscribed Then
            AddHandler PaletteVoiceHooks.HooksChanged, AddressOf OnVoiceHooksChanged
            _voiceHooksSubscribed = True
        End If

        ApplyPaletteTheme()
        UpdateVoiceButtons()
        ReloadIndexAndState(chkIncludeArchived.Checked)
        RefreshResults()
    End Sub

    Protected Overrides Sub OnShown(e As EventArgs)
        MyBase.OnShown(e)
        txtSearch.Focus()
        txtSearch.SelectAll()
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        If _themeSubscribed Then
            RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
            _themeSubscribed = False
        End If
        If _voiceHooksSubscribed Then
            RemoveHandler PaletteVoiceHooks.HooksChanged, AddressOf OnVoiceHooksChanged
            _voiceHooksSubscribed = False
        End If

        If _headerFont IsNot Nothing Then
            _headerFont.Dispose()
            _headerFont = Nothing
        End If
        If _titleFont IsNot Nothing Then
            _titleFont.Dispose()
            _titleFont = Nothing
        End If
        If _subtitleFont IsNot Nothing Then
            _subtitleFont.Dispose()
            _subtitleFont = Nothing
        End If
        If _badgeFont IsNot Nothing Then
            _badgeFont.Dispose()
            _badgeFont = Nothing
        End If
        If _tip IsNot Nothing Then
            _tip.Dispose()
            _tip = Nothing
        End If

        MyBase.OnFormClosed(e)
    End Sub

    Public Sub ResetAndFocus(Optional initialQuery As String = "")
        If IsDisposed Then Return
        HideNotice()
        txtSearch.Text = If(initialQuery, "")
        ReloadIndexAndState(chkIncludeArchived.Checked)
        RefreshResults()
        txtSearch.Focus()
        txtSearch.SelectionStart = txtSearch.TextLength
    End Sub

    Private Sub CenterOverOwnerAndClamp()
        If Owner IsNot Nothing AndAlso Not Owner.IsDisposed Then
            Dim targetX = Owner.Left + Math.Max(0, (Owner.Width - Me.Width) \ 2)
            Dim targetY = Owner.Top + Math.Max(0, (Owner.Height - Me.Height) \ 2)
            Me.StartPosition = FormStartPosition.Manual
            Me.Location = New Point(targetX, targetY)
        End If
        UiState.ClampDialogToWorkingArea(Me)
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        If InvokeRequired Then
            BeginInvoke(New MethodInvoker(AddressOf ApplyPaletteTheme))
        Else
            ApplyPaletteTheme()
        End If
    End Sub

    Private Sub OnVoiceHooksChanged(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        If InvokeRequired Then
            BeginInvoke(New MethodInvoker(AddressOf UpdateVoiceButtons))
        Else
            UpdateVoiceButtons()
        End If
    End Sub

    Private Sub ApplyPaletteTheme()
        If IsDisposed Then Return
        ThemeService.ApplyTheme(Me)

        Dim p = ThemeService.Palette
        Dim dark = ThemeService.IsDark
        lstResults.BackColor = p.WindowBackground
        lstResults.ForeColor = p.TextPrimary
        lblShortcutHint.ForeColor = p.TextMuted
        pnlFooter.BackColor = p.SurfaceRaised
        pnlFooterLeft.BackColor = p.SurfaceRaised
        pnlFooterRight.BackColor = p.SurfaceRaised
        tblSearch.BackColor = p.WindowBackground

        If pnlNotice.Visible Then
            Dim isWarn = (pnlNotice.Tag IsNot Nothing AndAlso String.Equals(pnlNotice.Tag.ToString(), "warn", StringComparison.Ordinal))
            If isWarn Then
                pnlNotice.BackColor = If(dark, WarnBannerDarkBack, WarnBannerLightBack)
                lblNotice.ForeColor = If(dark, WarnBannerDarkFore, WarnBannerLightFore)
            Else
                pnlNotice.BackColor = If(dark, DangerBannerDarkBack, DangerBannerLightBack)
                lblNotice.ForeColor = If(dark, DangerBannerDarkFore, DangerBannerLightFore)
            End If
        End If

        lstResults.Invalidate()
    End Sub

    Private Sub UpdateVoiceButtons()
        If IsDisposed Then Return
        Dim available = PaletteVoiceHooks.IsVoiceAvailable
        Dim hasSearch = PaletteVoiceHooks.HasSearchByVoice OrElse SessionVoiceInputRegistry.IsRegistered
        Dim hasDictate = PaletteVoiceHooks.HasDictateNewTask

        btnDictate.Visible = (hasSearch AndAlso hasDictate)
        If available Then
            If hasSearch Then
                _tip.SetToolTip(btnVoice, "Search palette by voice.")
            Else
                _tip.SetToolTip(btnVoice, "Dictate a new task by voice.")
            End If
            _tip.SetToolTip(btnDictate, "Dictate a new task directly without leaving the palette.")
        Else
            _tip.SetToolTip(btnVoice, SkillCatalogService.VoiceNotConfiguredReason)
        End If
    End Sub

    Private Sub ReloadIndexAndState(includeArchived As Boolean)
        Try
            _currentState = PaletteStateStore.Load(_portfolioRoot)
        Catch
            _currentState = New PaletteStateData()
        End Try

        Try
            _currentIndex = _indexService.BuildIndex(includeArchived:=includeArchived)
            _indexLoadedForArchived = includeArchived
        Catch
            _currentIndex = New List(Of PaletteItem)()
            _indexLoadedForArchived = includeArchived
        End Try
    End Sub

    Private Sub OnSearchTextChanged(sender As Object, e As EventArgs)
        HideNotice()
        Dim q = If(txtSearch.Text, "").Trim()
        If q.Length > 0 AndAlso PaletteIndexService.IsFreeFormShellQuery(q) Then
            ShowNotice("Free-form shell commands cannot be run from the command palette. Select a structured item instead.", isWarning:=True)
        End If
        RefreshResults()
    End Sub

    Private Sub OnIncludeArchivedChanged(sender As Object, e As EventArgs)
        If _indexLoadedForArchived <> chkIncludeArchived.Checked Then
            ReloadIndexAndState(chkIncludeArchived.Checked)
        End If
        RefreshResults()
    End Sub

    Private Sub RefreshResults()
        Dim prevItem = GetSelectedItem()
        Dim prevId = If(prevItem IsNot Nothing, prevItem.Id, "")
        Dim query = If(txtSearch.Text, "").Trim()
        Dim opts As New PaletteSearchOptions With {
            .IncludeArchived = chkIncludeArchived.Checked,
            .MaxPerCategory = 12,
            .MaxTotal = 80,
            .IncludeUnavailable = True
        }

        Dim searchResults = PaletteFuzzyMatcher.Search(_currentIndex, query, _currentState, opts)
        Dim nextRows As New List(Of PaletteRowEntry)()

        If query.Length = 0 Then
            Dim pinned As New List(Of PaletteSearchResult)()
            Dim recent As New List(Of PaletteSearchResult)()
            For Each res In searchResults
                If res Is Nothing OrElse res.Item Is Nothing Then Continue For
                If String.Equals(res.MatchTier, "pinned", StringComparison.OrdinalIgnoreCase) OrElse res.IsPinned Then
                    pinned.Add(res)
                Else
                    recent.Add(res)
                End If
            Next

            If pinned.Count > 0 Then
                nextRows.Add(PaletteRowEntry.CreateHeader(PinnedHeaderLabel))
                For Each res In pinned
                    nextRows.Add(PaletteRowEntry.CreateItem(res))
                Next
            End If
            If recent.Count > 0 Then
                nextRows.Add(PaletteRowEntry.CreateHeader(RecentHeaderLabel))
                For Each res In recent
                    nextRows.Add(PaletteRowEntry.CreateItem(res))
                Next
            End If
        Else
            Dim grouped As New Dictionary(Of PaletteCategory, List(Of PaletteSearchResult))()
            For Each res In searchResults
                If res Is Nothing OrElse res.Item Is Nothing Then Continue For
                Dim cat = res.Item.Category
                Dim bucket As List(Of PaletteSearchResult) = Nothing
                If Not grouped.TryGetValue(cat, bucket) Then
                    bucket = New List(Of PaletteSearchResult)()
                    grouped(cat) = bucket
                End If
                bucket.Add(res)
            Next

            For Each cat In PaletteCategoryMetadata.GetOrderedCategories()
                Dim bucket As List(Of PaletteSearchResult) = Nothing
                If Not grouped.TryGetValue(cat, bucket) OrElse bucket.Count = 0 Then Continue For
                nextRows.Add(PaletteRowEntry.CreateHeader(PaletteCategoryMetadata.GetDisplayName(cat)))
                For Each res In bucket
                    nextRows.Add(PaletteRowEntry.CreateItem(res))
                Next
            Next
        End If

        _rows = nextRows
        _suppressSelectionEvents = True
        lstResults.BeginUpdate()
        Try
            lstResults.Items.Clear()
            For Each row In _rows
                lstResults.Items.Add(row)
            Next

            Dim restoreIdx = -1
            If prevId.Length > 0 Then
                For i = 0 To _rows.Count - 1
                    Dim row = _rows(i)
                    If Not row.IsHeader AndAlso row.Item IsNot Nothing AndAlso
                       String.Equals(row.Item.Id, prevId, StringComparison.OrdinalIgnoreCase) Then
                        restoreIdx = i
                        Exit For
                    End If
                Next
            End If

            If restoreIdx >= 0 Then
                lstResults.SelectedIndex = restoreIdx
            Else
                lstResults.SelectedIndex = FindFirstSelectableIndex(_rows)
            End If
        Finally
            lstResults.EndUpdate()
            _suppressSelectionEvents = False
        End Try

        UpdateFooterActionState()
        lstResults.Invalidate()
    End Sub

    Public Shared Function FindFirstSelectableIndex(entries As IReadOnlyList(Of PaletteRowEntry)) As Integer
        If entries Is Nothing OrElse entries.Count = 0 Then Return -1
        For i = 0 To entries.Count - 1
            If entries(i) IsNot Nothing AndAlso Not entries(i).IsHeader Then Return i
        Next
        Return -1
    End Function

    Public Shared Function FindNextSelectableIndex(
        entries As IReadOnlyList(Of PaletteRowEntry),
        startIndex As Integer,
        delta As Integer) As Integer

        If entries Is Nothing OrElse entries.Count = 0 Then Return -1
        If delta = 0 Then
            If startIndex >= 0 AndAlso startIndex < entries.Count AndAlso
               entries(startIndex) IsNot Nothing AndAlso Not entries(startIndex).IsHeader Then
                Return startIndex
            End If
            Return FindFirstSelectableIndex(entries)
        End If

        Dim stepDir = If(delta > 0, 1, -1)
        Dim idx = startIndex
        If idx < 0 OrElse idx >= entries.Count Then
            idx = If(stepDir > 0, -1, entries.Count)
        End If

        Dim candidate = idx + stepDir
        While candidate >= 0 AndAlso candidate < entries.Count
            If entries(candidate) IsNot Nothing AndAlso Not entries(candidate).IsHeader Then
                Return candidate
            End If
            candidate += stepDir
        End While

        ' Stay on the current selectable item when reaching either edge.
        If startIndex >= 0 AndAlso startIndex < entries.Count AndAlso
           entries(startIndex) IsNot Nothing AndAlso Not entries(startIndex).IsHeader Then
            Return startIndex
        End If
        Return FindFirstSelectableIndex(entries)
    End Function

    Public Shared Function FindPageSelectableIndex(
        entries As IReadOnlyList(Of PaletteRowEntry),
        startIndex As Integer,
        pageDelta As Integer) As Integer

        If entries Is Nothing OrElse entries.Count = 0 Then Return -1
        Dim count = Math.Abs(pageDelta)
        If count <= 0 Then Return FindNextSelectableIndex(entries, startIndex, 0)
        Dim dir = If(pageDelta > 0, 1, -1)
        Dim current = startIndex
        For i = 1 To count
            Dim nxt = FindNextSelectableIndex(entries, current, dir)
            If nxt = current Then Exit For
            current = nxt
        Next
        Return current
    End Function

    Protected Overrides Function ProcessCmdKey(ByRef msg As Message, keyData As Keys) As Boolean
        Dim keyCode = keyData And Keys.KeyCode
        Dim mods = keyData And Keys.Modifiers

        If keyCode = Keys.Escape AndAlso mods = Keys.None Then
            CloseCancelled()
            Return True
        End If

        If keyCode = Keys.A AndAlso mods = Keys.Alt Then
            chkIncludeArchived.Checked = Not chkIncludeArchived.Checked
            Return True
        End If

        If keyCode = Keys.P AndAlso mods = Keys.Control Then
            TogglePinSelectedItem()
            Return True
        End If

        If keyCode = Keys.Down AndAlso mods = Keys.None Then
            MoveSelection(1)
            Return True
        End If

        If keyCode = Keys.Up AndAlso mods = Keys.None Then
            MoveSelection(-1)
            Return True
        End If

        If keyCode = Keys.PageDown AndAlso mods = Keys.None Then
            MoveSelectionPage(PageJumpCount)
            Return True
        End If

        If keyCode = Keys.PageUp AndAlso mods = Keys.None Then
            MoveSelectionPage(-PageJumpCount)
            Return True
        End If

        If keyCode = Keys.Enter AndAlso mods = Keys.None Then
            If Not btnVoice.Focused AndAlso Not btnDictate.Focused AndAlso Not btnClose.Focused Then
                ExecuteSelectedItem()
                Return True
            End If
        End If

        Return MyBase.ProcessCmdKey(msg, keyData)
    End Function

    Private Sub MoveSelection(delta As Integer)
        Dim nextIdx = FindNextSelectableIndex(_rows, lstResults.SelectedIndex, delta)
        If nextIdx >= 0 AndAlso nextIdx <> lstResults.SelectedIndex Then
            lstResults.SelectedIndex = nextIdx
        End If
    End Sub

    Private Sub MoveSelectionPage(pageDelta As Integer)
        Dim nextIdx = FindPageSelectableIndex(_rows, lstResults.SelectedIndex, pageDelta)
        If nextIdx >= 0 AndAlso nextIdx <> lstResults.SelectedIndex Then
            lstResults.SelectedIndex = nextIdx
        End If
    End Sub

    Private Sub OnResultsSelectedIndexChanged(sender As Object, e As EventArgs)
        If _suppressSelectionEvents Then Return
        Dim idx = lstResults.SelectedIndex
        If idx >= 0 AndAlso idx < _rows.Count AndAlso _rows(idx).IsHeader Then
            Dim snap = FindNextSelectableIndex(_rows, idx, 1)
            If snap < 0 OrElse (snap >= 0 AndAlso _rows(snap).IsHeader) Then
                snap = FindNextSelectableIndex(_rows, idx, -1)
            End If
            _suppressSelectionEvents = True
            Try
                lstResults.SelectedIndex = snap
            Finally
                _suppressSelectionEvents = False
            End Try
        End If
        UpdateFooterActionState()
    End Sub

    Private Sub OnResultsDoubleClick(sender As Object, e As EventArgs)
        ExecuteSelectedItem()
    End Sub

    Private Sub OnPinButtonClick(sender As Object, e As EventArgs)
        TogglePinSelectedItem()
        txtSearch.Focus()
    End Sub

    Private Sub OnRunButtonClick(sender As Object, e As EventArgs)
        ExecuteSelectedItem()
    End Sub

    Private Sub OnCloseButtonClick(sender As Object, e As EventArgs)
        CloseCancelled()
    End Sub

    Private Sub CloseCancelled()
        If Me.Modal Then
            Me.DialogResult = DialogResult.Cancel
        End If
        Me.Close()
    End Sub

    Private Function GetSelectedItem() As PaletteItem
        Dim idx = lstResults.SelectedIndex
        If idx < 0 OrElse idx >= _rows.Count Then Return Nothing
        Dim row = _rows(idx)
        If row Is Nothing OrElse row.IsHeader Then Return Nothing
        Return row.Item
    End Function

    Private Sub UpdateFooterActionState()
        Dim item = GetSelectedItem()
        If item Is Nothing Then
            btnPin.Enabled = False
            btnPin.Text = "&Pin (Ctrl+P)"
            btnRun.Enabled = False
            Return
        End If

        btnPin.Enabled = True
        Dim pinned = PaletteStateStore.IsPinned(_currentState, item.Id)
        btnPin.Text = If(pinned, "Un&pin (Ctrl+P)", "&Pin (Ctrl+P)")
        btnRun.Enabled = True
    End Sub

    Private Sub TogglePinSelectedItem()
        Dim item = GetSelectedItem()
        If item Is Nothing OrElse String.IsNullOrWhiteSpace(item.Id) Then Return
        Try
            Dim nowPinned = PaletteStateStore.TogglePin(item.Id, _portfolioRoot)
            _currentState = PaletteStateStore.Load(_portfolioRoot)
            RefreshResults()
            ShowNotice(If(nowPinned, $"Pinned '{item.Title}' to Pinned Favorites.", $"Removed '{item.Title}' from Pinned Favorites."), isWarning:=True)
        Catch ex As Exception
            ShowNotice($"Could not update favorite state: {ex.Message}", isWarning:=False)
        End Try
    End Sub

    Private Async Sub OnVoiceButtonClick(sender As Object, e As EventArgs)
        If _voiceInFlight OrElse IsDisposed Then Return
        If Not PaletteVoiceHooks.IsVoiceAvailable Then
            ShowNotice(SkillCatalogService.VoiceNotConfiguredReason, isWarning:=True)
            txtSearch.Focus()
            Return
        End If

        If PaletteVoiceHooks.HasSearchByVoice OrElse SessionVoiceInputRegistry.IsRegistered Then
            _voiceInFlight = True
            btnVoice.Enabled = False
            Try
                Dim existing = If(txtSearch.Text, "")
                Dim spoken = Await PaletteVoiceHooks.TrySearchByVoiceAsync(Me, existing)
                If IsDisposed Then Return
                If Not String.IsNullOrWhiteSpace(spoken) Then
                    txtSearch.Text = spoken.Trim()
                    txtSearch.SelectionStart = txtSearch.TextLength
                    HideNotice()
                End If
            Catch ex As Exception
                If IsDisposed Then Return
                ShowNotice($"Voice search failed: {ex.Message}", isWarning:=False)
            Finally
                _voiceInFlight = False
                If Not IsDisposed Then
                    btnVoice.Enabled = True
                    txtSearch.Focus()
                End If
            End Try
        Else
            Await RunVoiceDictationAsync()
        End If
    End Sub

    Private Async Sub OnDictateButtonClick(sender As Object, e As EventArgs)
        If _voiceInFlight OrElse IsDisposed Then Return
        If Not PaletteVoiceHooks.HasDictateNewTask Then
            ShowNotice(SkillCatalogService.VoiceNotConfiguredReason, isWarning:=True)
            txtSearch.Focus()
            Return
        End If
        Await RunVoiceDictationAsync()
    End Sub

    Private Async Function RunVoiceDictationAsync() As Task
        _voiceInFlight = True
        btnVoice.Enabled = False
        btnDictate.Enabled = False
        Try
            Dim ok = Await PaletteVoiceHooks.TryDictateNewTaskAsync(Me, _callbacks.DefaultRepoKey, _callbacks.DefaultTicketId)
            If IsDisposed Then Return
            If ok Then
                ReloadIndexAndState(chkIncludeArchived.Checked)
                RefreshResults()
                ShowNotice("Voice task captured.", isWarning:=True)
            End If
        Catch ex As Exception
            If IsDisposed Then Return
            ShowNotice($"Voice dictation failed: {ex.Message}", isWarning:=False)
        Finally
            _voiceInFlight = False
            If Not IsDisposed Then
                btnVoice.Enabled = True
                btnDictate.Enabled = True
                txtSearch.Focus()
            End If
        End Try
    End Function

    Private Sub ExecuteSelectedItem()
        Dim query = If(txtSearch.Text, "").Trim()
        If query.Length > 0 AndAlso PaletteIndexService.IsFreeFormShellQuery(query) Then
            ShowNotice("Free-form shell commands cannot be executed from the command palette.", isWarning:=False)
            Return
        End If

        Dim selected = GetSelectedItem()
        If selected Is Nothing Then Return

        If Not selected.IsAvailable Then
            Dim reason = If(String.IsNullOrWhiteSpace(selected.UnavailableReason),
                            "This item is currently unavailable.",
                            selected.UnavailableReason.Trim())
            ShowNotice($"Unavailable: {reason}", isWarning:=True)
            Return
        End If

        Dim resolved = PaletteIndexService.TryResolveExecutable(_currentIndex, selected.Id)
        If resolved Is Nothing Then
            ShowNotice("This item is no longer available in the palette index. Refresh and try again.", isWarning:=True)
            Return
        End If

        If resolved.Kind = PaletteItemKind.WorkflowSkill Then
            LaunchSkillItem(resolved)
            Return
        End If

        If resolved.RequiresConfirmation Then
            Dim confirmed = ShowDestructiveConfirmationCard(Me, resolved)
            If Not confirmed Then
                ShowNotice($"Cancelled '{resolved.Title}'. Nothing was run.", isWarning:=True)
                txtSearch.Focus()
                Return
            End If
        End If

        Dim ok = InvokeNonSkillExecution(resolved)
        If Not ok Then
            Return
        End If

        Try
            PaletteStateStore.RecordLaunch(resolved, Nothing, _portfolioRoot)
        Catch
            ' Recent history persistence must never abort a completed action.
        End Try

        ExecutedItem = resolved.Clone()
        RaiseEvent ItemExecuted(Me, ExecutedItem)
        If Me.Modal Then
            Me.DialogResult = DialogResult.OK
        End If
        Me.Close()
    End Sub

    Private Sub LaunchSkillItem(item As PaletteItem)
        Dim skill = _skillCatalog.GetSkillById(item.Id)
        If skill Is Nothing Then
            ShowNotice($"Workflow skill '{item.Title}' was not found in the skill catalog.", isWarning:=False)
            Return
        End If

        Dim outcome As SkillLaunchOutcome = Nothing
        If _callbacks.OpenSkillCard IsNot Nothing Then
            outcome = _callbacks.OpenSkillCard(Me, skill, _callbacks.DefaultRepoKey, _callbacks.DefaultTicketId)
        Else
            Using card As New FormSkillLaunchCard(
                skill,
                _skillLauncher,
                Nothing,
                Nothing,
                If(Not String.IsNullOrWhiteSpace(item.RepoKey), item.RepoKey, _callbacks.DefaultRepoKey),
                If(Not String.IsNullOrWhiteSpace(item.TicketId), item.TicketId, _callbacks.DefaultTicketId),
                _portfolioRoot)
                If card.ShowDialog(Me) = DialogResult.OK Then
                    outcome = card.ResultOutcome
                End If
            End Using
        End If

        If outcome Is Nothing OrElse Not outcome.Launched Then
            Return
        End If

        LastSkillOutcome = outcome
        ExecutedItem = item.Clone()
        RaiseEvent ItemExecuted(Me, ExecutedItem)
        If Me.Modal Then
            Me.DialogResult = DialogResult.OK
        End If
        Me.Close()
    End Sub

    Private Function InvokeNonSkillExecution(item As PaletteItem) As Boolean
        Try
            If _callbacks.OnExecuteItem IsNot Nothing Then
                Return _callbacks.OnExecuteItem(Me, item.Clone())
            End If

            Select Case item.Kind
                Case PaletteItemKind.Project
                    If _callbacks.OpenProject IsNot Nothing Then
                        _callbacks.OpenProject.Invoke(item.RepoKey)
                        Return True
                    End If
                Case PaletteItemKind.Ticket
                    If _callbacks.OpenTicket IsNot Nothing Then
                        _callbacks.OpenTicket.Invoke(item.RepoKey, item.TicketId)
                        Return True
                    End If
                    If PaletteNavigationHooks.HasOpenTicketWorkbench Then
                        Return PaletteNavigationHooks.TryOpenTicketWorkbench(Me, item.RepoKey, item.TicketId)
                    End If
                Case PaletteItemKind.OpenWindow
                    If _callbacks.FocusWindow IsNot Nothing Then
                        _callbacks.FocusWindow.Invoke(item.ActionPayload)
                        Return True
                    End If
                Case PaletteItemKind.WorkspacePreset
                    If _callbacks.RestorePreset IsNot Nothing Then
                        _callbacks.RestorePreset.Invoke(item.ActionPayload)
                        Return True
                    End If
                Case PaletteItemKind.PortfolioAction
                    If _callbacks.ExecutePortfolioAction IsNot Nothing Then
                        _callbacks.ExecutePortfolioAction.Invoke(item.ActionPayload)
                        Return True
                    End If
                Case PaletteItemKind.BuildRunScript
                    If _callbacks.RunBuildScript IsNot Nothing Then
                        Return _callbacks.RunBuildScript(Me, item.Clone())
                    End If
                    If PaletteLauncherHooks.HasCommandRunner Then
                        Return PaletteLauncherHooks.TryRunCommand(Me, item.Clone())
                    End If
            End Select

            ShowNotice($"No execution handler is wired for '{item.Title}' yet.", isWarning:=True)
            Return False
        Catch ex As Exception
            ShowNotice($"Could not run '{item.Title}': {ex.Message}", isWarning:=False)
            Return False
        End Try
    End Function

    Private Sub ShowNotice(message As String, isWarning As Boolean)
        lblNotice.Text = If(message, "").Trim()
        pnlNotice.Tag = If(isWarning, "warn", "danger")
        pnlNotice.Visible = (lblNotice.Text.Length > 0)
        ApplyPaletteTheme()
    End Sub

    Private Sub HideNotice()
        pnlNotice.Visible = False
        lblNotice.Text = ""
    End Sub

    ''' <summary>
    ''' Explicit high-contrast confirmation card for destructive or one-way non-skill actions.
    ''' AcceptButton remains Nothing and the confirm button stays disabled until the checkbox is checked,
    ''' so a single Enter press can never execute a dangerous command silently.
    ''' </summary>
    Public Shared Function ShowDestructiveConfirmationCard(owner As IWin32Window, item As PaletteItem) As Boolean
        If item Is Nothing Then Return False
        Dim isDestructive = (item.SafetyKind = PaletteSafetyKind.DestructiveOneWay)
        Dim dark = ThemeService.IsDark
        Dim bannerBack = If(isDestructive,
                            If(dark, DangerBannerDarkBack, DangerBannerLightBack),
                            If(dark, WarnBannerDarkBack, WarnBannerLightBack))
        Dim bannerFore = If(isDestructive,
                            If(dark, DangerBannerDarkFore, DangerBannerLightFore),
                            If(dark, WarnBannerDarkFore, WarnBannerLightFore))
        Dim warningText = If(Not String.IsNullOrWhiteSpace(item.SafetyWarning),
                             item.SafetyWarning.Trim(),
                             If(isDestructive,
                                "This action is destructive or one-way and cannot be undone automatically.",
                                "This action requires explicit confirmation before running."))

        Using dlg As New Form()
            dlg.SuspendLayout()
            dlg.Text = If(isDestructive, "Confirm Destructive Action", "Confirm Action")
            dlg.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
            dlg.AutoScaleMode = AutoScaleMode.Font
            dlg.ClientSize = New Size(520, 260)
            dlg.MinimumSize = New Size(420, 220)
            dlg.FormBorderStyle = FormBorderStyle.Sizable
            dlg.MaximizeBox = True
            dlg.MinimizeBox = True
            dlg.StartPosition = FormStartPosition.CenterParent
            dlg.Font = New Font("Segoe UI", 9.0F)

            Dim tbl As New TableLayoutPanel With {
                .Name = "tblConfirm",
                .Dock = DockStyle.Fill,
                .ColumnCount = 1,
                .RowCount = 4,
                .Padding = New Padding(14, 12, 14, 12)
            }
            tbl.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))

            Dim pnlWarn As New Panel With {
                .Name = "pnlConfirmWarn",
                .Dock = DockStyle.Fill,
                .AutoSize = True,
                .AutoSizeMode = AutoSizeMode.GrowAndShrink,
                .Padding = New Padding(10, 8, 10, 8),
                .Margin = New Padding(0, 0, 0, 10)
            }
            Dim lblWarn As New Label With {
                .Name = "lblConfirmWarn",
                .AutoSize = True,
                .Dock = DockStyle.Fill,
                .UseMnemonic = False,
                .Font = New Font(dlg.Font, FontStyle.Bold),
                .Text = warningText
            }
            pnlWarn.Controls.Add(lblWarn)

            Dim lblDetail As New Label With {
                .Name = "lblConfirmDetail",
                .AutoSize = True,
                .Dock = DockStyle.Fill,
                .UseMnemonic = False,
                .Text = $"Action: {item.Title}{Environment.NewLine}{item.Subtitle}"
            }

            Dim chkConfirm As New CheckBox With {
                .Name = "chkConfirm",
                .Text = "I understand the impact and want to run this action",
                .AutoSize = True,
                .Checked = False,
                .Margin = New Padding(0, 8, 0, 10),
                .AccessibleName = "Confirm destructive action checkbox"
            }

            Dim pnlBtns As New FlowLayoutPanel With {
                .Name = "pnlButtons",
                .Dock = DockStyle.Fill,
                .FlowDirection = FlowDirection.RightToLeft,
                .AutoSize = True,
                .AutoSizeMode = AutoSizeMode.GrowAndShrink,
                .WrapContents = False
            }
            Dim btnDlgCancel As New Button With {
                .Name = "btnDlgCancel",
                .Text = "Cancel",
                .DialogResult = DialogResult.Cancel,
                .AutoSize = True,
                .MinimumSize = New Size(86, 30),
                .Padding = New Padding(12, 0, 12, 0)
            }
            Dim btnConfirm As New Button With {
                .Name = "btnConfirmRun",
                .Text = If(isDestructive, "Run Destructive Action", "Confirm & Run"),
                .DialogResult = DialogResult.OK,
                .Enabled = False,
                .AutoSize = True,
                .MinimumSize = New Size(130, 30),
                .Padding = New Padding(12, 0, 12, 0),
                .Margin = New Padding(0, 0, 8, 0)
            }
            pnlBtns.Controls.AddRange({btnDlgCancel, btnConfirm})

            AddHandler chkConfirm.CheckedChanged, Sub()
                                                      btnConfirm.Enabled = chkConfirm.Checked
                                                  End Sub

            tbl.Controls.Add(pnlWarn, 0, 0)
            tbl.Controls.Add(lblDetail, 0, 1)
            tbl.Controls.Add(chkConfirm, 0, 2)
            tbl.Controls.Add(pnlBtns, 0, 3)

            dlg.Controls.Add(tbl)
            ' AcceptButton stays Nothing so Enter never executes a destructive action silently.
            dlg.CancelButton = btnDlgCancel
            dlg.AcceptButton = Nothing
            AddHandler dlg.Shown, Sub() btnDlgCancel.Focus()

            dlg.ResumeLayout(False)
            dlg.PerformLayout()
            UiState.ClampDialogToWorkingArea(dlg)
            ThemeService.ApplyTheme(dlg)
            pnlWarn.BackColor = bannerBack
            lblWarn.ForeColor = bannerFore

            Return dlg.ShowDialog(owner) = DialogResult.OK
        End Using
    End Function

    ' ---- Owner-drawn ListBox rendering ----

    Private Sub OnResultsMeasureItem(sender As Object, e As MeasureItemEventArgs)
        If e.Index < 0 OrElse e.Index >= _rows.Count Then Return
        Dim row = _rows(e.Index)
        e.ItemHeight = If(row IsNot Nothing AndAlso row.IsHeader, HeaderRowHeight, ItemRowHeight)
    End Sub

    Private Sub OnResultsDrawItem(sender As Object, e As DrawItemEventArgs)
        If e.Index < 0 OrElse e.Index >= _rows.Count Then Return
        Dim row = _rows(e.Index)
        If row Is Nothing Then Return

        Dim g = e.Graphics
        Dim bounds = e.Bounds
        Dim p = ThemeService.Palette
        Dim dark = ThemeService.IsDark

        If row.IsHeader Then
            Dim hBack = If(dark, HeaderDarkBack, HeaderLightBack)
            Dim hFore = If(dark, HeaderDarkFore, HeaderLightFore)
            Using bgBrush As New SolidBrush(hBack)
                g.FillRectangle(bgBrush, bounds)
            End Using
            Dim textRect As New Rectangle(bounds.Left + 10, bounds.Top, Math.Max(10, bounds.Width - 20), bounds.Height)
            TextRenderer.DrawText(g, row.HeaderTitle, _headerFont, textRect, hFore,
                                  TextFormatFlags.Left Or TextFormatFlags.VerticalCenter Or TextFormatFlags.EndEllipsis Or TextFormatFlags.NoPrefix)
            Return
        End If

        Dim res = row.Result
        Dim item = row.Item
        If item Is Nothing Then Return

        Dim isSelected = ((e.State And DrawItemState.Selected) = DrawItemState.Selected)
        Dim rowBack = If(isSelected, p.SurfaceSelected, If(Not item.IsAvailable, If(dark, MutedDarkBack, MutedLightBack), p.WindowBackground))
        Dim titleFore = If(Not item.IsAvailable, If(dark, MutedDarkFore, MutedLightFore), p.TextPrimary)
        Dim subFore = If(Not item.IsAvailable, If(dark, MutedDarkFore, MutedLightFore), p.TextMuted)

        Using bgBrush As New SolidBrush(rowBack)
            g.FillRectangle(bgBrush, bounds)
        End Using

        ' Draw right-aligned badges (Pinned, Recent, Safety)
        Dim badgeRight = bounds.Right - 10
        If item.RequiresConfirmation Then
            Dim isDestr = (item.SafetyKind = PaletteSafetyKind.DestructiveOneWay)
            Dim bText = If(isDestr, "ONE-WAY", "CONFIRM")
            Dim bBack = If(isDestr, If(dark, DangerBannerDarkBack, DangerBannerLightBack), If(dark, WarnBannerDarkBack, WarnBannerLightBack))
            Dim bFore = If(isDestr, If(dark, DangerBannerDarkFore, DangerBannerLightFore), If(dark, WarnBannerDarkFore, WarnBannerLightFore))
            badgeRight = DrawBadge(g, bText, bFore, bBack, badgeRight, bounds.Top + 7)
        End If
        If res IsNot Nothing AndAlso res.IsPinned Then
            badgeRight = DrawBadge(g, "PINNED", If(dark, PinBadgeDarkFore, PinBadgeLightFore), If(dark, PinBadgeDarkBack, PinBadgeLightBack), badgeRight, bounds.Top + 7)
        ElseIf res IsNot Nothing AndAlso res.IsRecent Then
            badgeRight = DrawBadge(g, "RECENT", If(dark, RecentBadgeDarkFore, RecentBadgeLightFore), If(dark, RecentBadgeDarkBack, RecentBadgeLightBack), badgeRight, bounds.Top + 7)
        End If
        If item.IsArchived Then
            badgeRight = DrawBadge(g, "ARCHIVED", If(dark, MutedDarkFore, MutedLightFore), If(dark, HeaderDarkBack, HeaderLightBack), badgeRight, bounds.Top + 7)
        End If

        Dim textLeft = bounds.Left + 12
        Dim titleWidth = Math.Max(40, badgeRight - textLeft - 8)
        Dim titleRect As New Rectangle(textLeft, bounds.Top + 5, titleWidth, 20)
        TextRenderer.DrawText(g, item.Title, _titleFont, titleRect, titleFore,
                              TextFormatFlags.Left Or TextFormatFlags.VerticalCenter Or TextFormatFlags.EndEllipsis Or TextFormatFlags.NoPrefix)

        Dim subLine = If(Not item.IsAvailable AndAlso Not String.IsNullOrWhiteSpace(item.UnavailableReason),
                         $"Unavailable: {item.UnavailableReason.Trim()}",
                         item.Subtitle)
        Dim subRect As New Rectangle(textLeft, bounds.Top + 25, Math.Max(40, bounds.Width - 24), 18)
        TextRenderer.DrawText(g, subLine, _subtitleFont, subRect, subFore,
                              TextFormatFlags.Left Or TextFormatFlags.VerticalCenter Or TextFormatFlags.EndEllipsis Or TextFormatFlags.NoPrefix)

        ' Thin subtle bottom separator
        Using sepPen As New Pen(p.Border)
            g.DrawLine(sepPen, bounds.Left, bounds.Bottom - 1, bounds.Right, bounds.Bottom - 1)
        End Using
    End Sub

    Private Function DrawBadge(g As Graphics, text As String, foreColor As Color, backColor As Color, rightEdge As Integer, topY As Integer) As Integer
        Dim measured = TextRenderer.MeasureText(g, text, _badgeFont, New Size(200, 18), TextFormatFlags.NoPadding)
        Dim w = measured.Width + 10
        Dim h = 16
        Dim rect As New Rectangle(rightEdge - w, topY, w, h)
        Using br As New SolidBrush(backColor)
            g.FillRectangle(br, rect)
        End Using
        TextRenderer.DrawText(g, text, _badgeFont, rect, foreColor,
                              TextFormatFlags.HorizontalCenter Or TextFormatFlags.VerticalCenter Or TextFormatFlags.NoPadding Or TextFormatFlags.NoPrefix)
        Return rect.Left - 6
    End Function
End Class
