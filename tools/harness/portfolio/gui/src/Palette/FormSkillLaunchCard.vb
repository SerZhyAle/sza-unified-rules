Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Threading

''' <summary>
''' Compact 2-3 field Guided Skill Launch Card opened from the Command Palette (CANONR-0934 / CANONR-1004).
''' Dynamically renders pickers for the skill's fields (project, ticket filtered by project, remarks,
''' AI runtime/provider, choice, toggle), updates a read-only plain-language "What will happen" preview live,
''' defaults launch destination to Embedded Session Deck with an external pop-out checkbox, shows honest
''' unavailable banners, and enforces explicit confirmation for ConfirmRequired / DestructiveOneWay skills.
''' </summary>
Public Class FormSkillLaunchCard
    Inherits Form

    Private NotInheritable Class ProjectComboItem
        Public ReadOnly Property RepoKey As String
        Public ReadOnly Property DisplayText As String

        Public Sub New(repoKey As String, displayText As String)
            Me.RepoKey = If(repoKey, "").Trim()
            Me.DisplayText = If(displayText, "").Trim()
        End Sub

        Public Overrides Function ToString() As String
            Return DisplayText
        End Function
    End Class

    Private NotInheritable Class ChoiceComboItem
        Public ReadOnly Property Value As String
        Public ReadOnly Property DisplayText As String

        Public Sub New(value As String, displayText As String)
            Me.Value = If(value, "")
            Me.DisplayText = If(displayText, "")
        End Sub

        Public Overrides Function ToString() As String
            Return DisplayText
        End Function
    End Class

    Private NotInheritable Class RuntimeComboItem
        Public ReadOnly Property Runtime As SessionRuntimeKind
        Public ReadOnly Property DisplayText As String

        Public Sub New(runtime As SessionRuntimeKind)
            Me.Runtime = runtime
            Me.DisplayText = SessionRuntimeMetadata.GetDisplayName(runtime)
        End Sub

        Public Overrides Function ToString() As String
            Return DisplayText
        End Function
    End Class

    ' WCAG AA (>= 4.5:1) Light & Dark color tokens
    Public Shared ReadOnly DestructiveBannerLightFore As Color = Color.FromArgb(156, 20, 32)
    Public Shared ReadOnly DestructiveBannerLightBack As Color = Color.FromArgb(255, 236, 238)
    Public Shared ReadOnly DestructiveBannerDarkFore As Color = Color.FromArgb(255, 198, 202)
    Public Shared ReadOnly DestructiveBannerDarkBack As Color = Color.FromArgb(92, 22, 30)

    Public Shared ReadOnly ConfirmBannerLightFore As Color = Color.FromArgb(124, 68, 0)
    Public Shared ReadOnly ConfirmBannerLightBack As Color = Color.FromArgb(255, 244, 214)
    Public Shared ReadOnly ConfirmBannerDarkFore As Color = Color.FromArgb(255, 224, 150)
    Public Shared ReadOnly ConfirmBannerDarkBack As Color = Color.FromArgb(78, 52, 10)

    Public Shared ReadOnly UnavailableBannerLightFore As Color = Color.FromArgb(78, 86, 96)
    Public Shared ReadOnly UnavailableBannerLightBack As Color = Color.FromArgb(240, 243, 246)
    Public Shared ReadOnly UnavailableBannerDarkFore As Color = Color.FromArgb(212, 220, 230)
    Public Shared ReadOnly UnavailableBannerDarkBack As Color = Color.FromArgb(44, 50, 58)

    Private Const AvailabilityDebounceMs As Integer = 180

    Private ReadOnly _skill As SkillDescriptor
    Private ReadOnly _launchService As SkillLaunchService
    Private ReadOnly _repos As List(Of RepoInfo)
    Private ReadOnly _ticketsProvider As Func(Of String, IReadOnlyList(Of PaletteItem))
    Private ReadOnly _defaultRepoKey As String
    Private ReadOnly _defaultTicketId As String
    Private ReadOnly _portfolioRoot As String
    Private ReadOnly _fieldControls As New Dictionary(Of String, Control)(StringComparer.OrdinalIgnoreCase)
    Private ReadOnly _ticketPickers As New List(Of KeyValuePair(Of SkillFieldDescriptor, ComboBox))()

    Private _availDebounceTimer As System.Windows.Forms.Timer
    Private _availCts As CancellationTokenSource
    Private _availSeq As Integer = 0
    Private _lastAvailability As SkillAvailabilityResult = New SkillAvailabilityResult()
    Private _lastPreview As SkillLaunchPreview = Nothing
    Private _lastEffectiveSafety As PaletteSafetyKind = PaletteSafetyKind.Routine
    Private _suppressFieldEvents As Boolean = False
    Private _launching As Boolean = False
    Private _themeSubscribed As Boolean = False

    Private _titleFont As Font
    Private _boldFont As Font
    Private _tip As ToolTip

    Private tblRoot As TableLayoutPanel
    Private pnlHeader As Panel
    Private lblSkillTitle As Label
    Private lblSkillSummary As Label
    Private pnlUnavailableBanner As TableLayoutPanel
    Private lblUnavailableReason As Label
    Private btnSwitchProvider As Button
    Private tblFields As TableLayoutPanel
    Private pnlDestination As FlowLayoutPanel
    Private lblDestination As Label
    Private chkPopOutExternal As CheckBox
    Private lblPreviewHeading As Label
    Private txtPreview As TextBox
    Private pnlSafetyBanner As TableLayoutPanel
    Private lblSafetyWarning As Label
    Private chkConfirmSafety As CheckBox
    Private tblFooter As TableLayoutPanel
    Private lblInlineStatus As Label
    Private pnlButtons As FlowLayoutPanel
    Private btnCancel As Button
    Private btnLaunch As Button

    Public Property ResultRequest As SkillLaunchRequest = Nothing
    Public Property ResultOutcome As SkillLaunchOutcome = Nothing

    Public Event SkillLaunched As EventHandler(Of SkillLaunchOutcome)

    Public Sub New(
        skill As SkillDescriptor,
        Optional launchService As SkillLaunchService = Nothing,
        Optional repos As IReadOnlyList(Of RepoInfo) = Nothing,
        Optional ticketsProvider As Func(Of String, IReadOnlyList(Of PaletteItem)) = Nothing,
        Optional defaultRepoKey As String = "",
        Optional defaultTicketId As String = "",
        Optional portfolioRoot As String = Nothing)

        If skill Is Nothing Then Throw New ArgumentNullException(NameOf(skill))
        _skill = skill.Clone()
        _launchService = If(launchService, New SkillLaunchService())
        _repos = If(repos IsNot Nothing, New List(Of RepoInfo)(repos), SafeLoadRepos())
        _ticketsProvider = ticketsProvider
        _defaultRepoKey = If(defaultRepoKey, "").Trim()
        _defaultTicketId = If(defaultTicketId, "").Trim()
        _portfolioRoot = portfolioRoot
        _lastEffectiveSafety = _skill.SafetyKind

        _availDebounceTimer = New System.Windows.Forms.Timer() With {
            .Interval = AvailabilityDebounceMs
        }
        AddHandler _availDebounceTimer.Tick, AddressOf OnAvailabilityDebounceTick

        InitializeComponent()
        BuildDynamicFieldRows()
        RefreshDependentTicketPickers()
        RefreshPreviewAndGuardrails()
    End Sub

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        Me.Text = $"Run Skill: {_skill.Title}"
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(660, 580)
        Me.MinimumSize = New Size(540, 460)
        Me.FormBorderStyle = FormBorderStyle.Sizable
        Me.MaximizeBox = True
        Me.MinimizeBox = True
        Me.ShowInTaskbar = False
        Me.StartPosition = FormStartPosition.CenterParent
        Me.Font = New Font("Segoe UI", 9.0F)
        Me.KeyPreview = True

        _titleFont = New Font("Segoe UI", 12.0F, FontStyle.Bold)
        _boldFont = New Font("Segoe UI", 9.0F, FontStyle.Bold)
        _tip = New ToolTip()

        tblRoot = New TableLayoutPanel With {
            .Name = "tblRoot",
            .Dock = DockStyle.Fill,
            .ColumnCount = 1,
            .RowCount = 7,
            .Padding = New Padding(16, 12, 16, 12)
        }
        tblRoot.SuspendLayout()
        tblRoot.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblRoot.RowStyles.Add(New RowStyle(SizeType.AutoSize))        ' 0: Header
        tblRoot.RowStyles.Add(New RowStyle(SizeType.AutoSize))        ' 1: Unavailable banner
        tblRoot.RowStyles.Add(New RowStyle(SizeType.AutoSize))        ' 2: Dynamic 2-3 fields
        tblRoot.RowStyles.Add(New RowStyle(SizeType.AutoSize))        ' 3: Launch destination
        tblRoot.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F)) ' 4: What will happen preview
        tblRoot.RowStyles.Add(New RowStyle(SizeType.AutoSize))        ' 5: Safety warning banner
        tblRoot.RowStyles.Add(New RowStyle(SizeType.AutoSize))        ' 6: Footer buttons

        ' Row 0: Header
        pnlHeader = New Panel With {
            .Name = "pnlHeader",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .Margin = New Padding(0, 0, 0, 10)
        }
        Dim tblHdr As New TableLayoutPanel With {
            .Name = "tblHdr",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .ColumnCount = 1,
            .RowCount = 2
        }
        tblHdr.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblHdr.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblHdr.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        lblSkillTitle = New Label With {
            .Name = "lblSkillTitle",
            .Text = _skill.Title,
            .Font = _titleFont,
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .UseMnemonic = False,
            .Margin = New Padding(0, 0, 0, 2)
        }
        lblSkillSummary = New Label With {
            .Name = "lblSkillSummary",
            .Text = _skill.Summary,
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .UseMnemonic = False,
            .Margin = Padding.Empty
        }
        tblHdr.Controls.Add(lblSkillTitle, 0, 0)
        tblHdr.Controls.Add(lblSkillSummary, 0, 1)
        pnlHeader.Controls.Add(tblHdr)

        ' Row 1: Honest unavailable banner (hidden when available)
        pnlUnavailableBanner = New TableLayoutPanel With {
            .Name = "pnlUnavailableBanner",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .ColumnCount = 2,
            .RowCount = 1,
            .Padding = New Padding(10, 8, 10, 8),
            .Margin = New Padding(0, 0, 0, 10),
            .Visible = False
        }
        pnlUnavailableBanner.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlUnavailableBanner.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        pnlUnavailableBanner.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        lblUnavailableReason = New Label With {
            .Name = "lblUnavailableReason",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .UseMnemonic = False,
            .Anchor = AnchorStyles.Left,
            .AccessibleName = "Skill availability diagnostic"
        }
        btnSwitchProvider = New Button With {
            .Name = "btnSwitchProvider",
            .Text = "Switch Provider",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 28),
            .Padding = New Padding(8, 0, 8, 0),
            .Margin = New Padding(10, 0, 0, 0),
            .Visible = False,
            .AccessibleName = "Switch to suggested available provider"
        }
        AddHandler btnSwitchProvider.Click, AddressOf OnSwitchProviderClick
        pnlUnavailableBanner.Controls.Add(lblUnavailableReason, 0, 0)
        pnlUnavailableBanner.Controls.Add(btnSwitchProvider, 1, 0)

        ' Row 2: Dynamic 2-3 field container
        tblFields = New TableLayoutPanel With {
            .Name = "tblFields",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .ColumnCount = 2,
            .RowCount = 0,
            .Margin = New Padding(0, 0, 0, 10)
        }
        tblFields.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblFields.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))

        ' Row 3: Launch destination control (Embedded Session Deck default + pop-out option)
        pnlDestination = New FlowLayoutPanel With {
            .Name = "pnlDestination",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .WrapContents = True,
            .FlowDirection = FlowDirection.LeftToRight,
            .Margin = New Padding(0, 0, 0, 10),
            .Padding = New Padding(8, 6, 8, 6)
        }
        lblDestination = New Label With {
            .Name = "lblDestination",
            .Text = "Destination: Embedded Session Deck",
            .AutoSize = True,
            .Anchor = AnchorStyles.Left,
            .Font = _boldFont,
            .Margin = New Padding(0, 3, 16, 2),
            .UseMnemonic = False
        }
        chkPopOutExternal = New CheckBox With {
            .Name = "chkPopOutExternal",
            .Text = "Pop out to &external terminal",
            .AutoSize = True,
            .Checked = False,
            .Margin = New Padding(0, 2, 0, 2),
            .AccessibleName = "Pop out to external terminal"
        }
        AddHandler chkPopOutExternal.CheckedChanged, AddressOf OnFieldInputChanged
        pnlDestination.Controls.AddRange({lblDestination, chkPopOutExternal})

        ' Row 4: Read-only "What will happen" live preview panel
        Dim tblPreview As New TableLayoutPanel With {
            .Name = "tblPreview",
            .Dock = DockStyle.Fill,
            .ColumnCount = 1,
            .RowCount = 2,
            .Margin = New Padding(0, 0, 0, 10)
        }
        tblPreview.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblPreview.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblPreview.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))

        lblPreviewHeading = New Label With {
            .Name = "lblPreviewHeading",
            .Text = "What will happen",
            .Font = _boldFont,
            .AutoSize = True,
            .Margin = New Padding(0, 0, 0, 4)
        }
        txtPreview = New TextBox With {
            .Name = "txtPreview",
            .Dock = DockStyle.Fill,
            .Multiline = True,
            .ReadOnly = True,
            .WordWrap = True,
            .ScrollBars = ScrollBars.Vertical,
            .MinimumSize = New Size(0, 110),
            .AccessibleName = "What will happen preview"
        }
        tblPreview.Controls.Add(lblPreviewHeading, 0, 0)
        tblPreview.Controls.Add(txtPreview, 0, 1)

        ' Row 5: High-contrast WCAG AA warning banner + explicit confirmation checkbox
        pnlSafetyBanner = New TableLayoutPanel With {
            .Name = "pnlSafetyBanner",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .ColumnCount = 1,
            .RowCount = 2,
            .Padding = New Padding(10, 8, 10, 8),
            .Margin = New Padding(0, 0, 0, 10),
            .Visible = False
        }
        pnlSafetyBanner.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlSafetyBanner.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        pnlSafetyBanner.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        lblSafetyWarning = New Label With {
            .Name = "lblSafetyWarning",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .Font = _boldFont,
            .UseMnemonic = False,
            .Margin = New Padding(0, 0, 0, 6),
            .AccessibleName = "Safety confirmation warning"
        }
        chkConfirmSafety = New CheckBox With {
            .Name = "chkConfirmSafety",
            .Text = "I understand the public or irreversible impact and want to proceed",
            .AutoSize = True,
            .Checked = False,
            .AccessibleName = "Explicit confirmation checkbox"
        }
        AddHandler chkConfirmSafety.CheckedChanged, AddressOf OnConfirmSafetyChanged
        pnlSafetyBanner.Controls.Add(lblSafetyWarning, 0, 0)
        pnlSafetyBanner.Controls.Add(chkConfirmSafety, 0, 1)

        ' Row 6: Footer bar
        tblFooter = New TableLayoutPanel With {
            .Name = "tblFooter",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .ColumnCount = 2,
            .RowCount = 1,
            .Margin = Padding.Empty
        }
        tblFooter.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblFooter.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblFooter.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        lblInlineStatus = New Label With {
            .Name = "lblInlineStatus",
            .AutoSize = True,
            .Dock = DockStyle.Fill,
            .Anchor = AnchorStyles.Left,
            .UseMnemonic = False,
            .AccessibleName = "Launch card status message"
        }
        pnlButtons = New FlowLayoutPanel With {
            .Name = "pnlButtons",
            .Dock = DockStyle.Fill,
            .AutoSize = True,
            .WrapContents = False,
            .FlowDirection = FlowDirection.RightToLeft,
            .Margin = Padding.Empty,
            .Padding = Padding.Empty
        }
        btnCancel = New Button With {
            .Name = "btnCancel",
            .Text = "Cancel",
            .DialogResult = DialogResult.Cancel,
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(82, 30),
            .Padding = New Padding(12, 0, 12, 0)
        }
        btnLaunch = New Button With {
            .Name = "btnLaunch",
            .Text = "&Launch",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(94, 30),
            .Padding = New Padding(12, 0, 12, 0),
            .Margin = New Padding(0, 0, 8, 0),
            .Enabled = False,
            .AccessibleName = "Launch workflow skill"
        }
        AddHandler btnLaunch.Click, AddressOf OnLaunchButtonClick
        pnlButtons.Controls.AddRange({btnCancel, btnLaunch})

        tblFooter.Controls.Add(lblInlineStatus, 0, 0)
        tblFooter.Controls.Add(pnlButtons, 1, 0)

        tblRoot.Controls.Add(pnlHeader, 0, 0)
        tblRoot.Controls.Add(pnlUnavailableBanner, 0, 1)
        tblRoot.Controls.Add(tblFields, 0, 2)
        tblRoot.Controls.Add(pnlDestination, 0, 3)
        tblRoot.Controls.Add(tblPreview, 0, 4)
        tblRoot.Controls.Add(pnlSafetyBanner, 0, 5)
        tblRoot.Controls.Add(tblFooter, 0, 6)

        Me.Controls.Add(tblRoot)
        Me.CancelButton = btnCancel
        tblRoot.ResumeLayout(False)
        tblRoot.PerformLayout()
        Me.ResumeLayout(False)
        Me.PerformLayout()
    End Sub

    Private Sub BuildDynamicFieldRows()
        _suppressFieldEvents = True
        tblFields.SuspendLayout()
        Try
            tblFields.Controls.Clear()
            tblFields.RowStyles.Clear()
            _fieldControls.Clear()
            _ticketPickers.Clear()

            Dim fields = If(_skill.Fields, New List(Of SkillFieldDescriptor)())
            tblFields.RowCount = fields.Count

            For i = 0 To fields.Count - 1
                Dim field = fields(i)
                If field Is Nothing Then Continue For
                tblFields.RowStyles.Add(New RowStyle(SizeType.AutoSize))

                Dim reqMark = If(field.IsRequired, " *", "")
                Dim lbl As New Label With {
                    .Name = $"lblField_{field.Key}",
                    .Text = $"{field.Label}{reqMark}:",
                    .AutoSize = True,
                    .Anchor = AnchorStyles.Left,
                    .Margin = New Padding(0, 5, 10, 6),
                    .UseMnemonic = False
                }

                Dim inputCtrl = CreateInputControlForField(field)
                If Not String.IsNullOrWhiteSpace(field.HelpText) Then
                    _tip.SetToolTip(lbl, field.HelpText)
                    _tip.SetToolTip(inputCtrl, field.HelpText)
                End If

                _fieldControls(field.Key) = inputCtrl
                tblFields.Controls.Add(lbl, 0, i)
                tblFields.Controls.Add(inputCtrl, 1, i)
            Next
        Finally
            tblFields.ResumeLayout(False)
            tblFields.PerformLayout()
            _suppressFieldEvents = False
        End Try
    End Sub

    Private Function CreateInputControlForField(field As SkillFieldDescriptor) As Control
        Select Case field.Kind
            Case SkillFieldKind.ProjectPicker
                Dim cmb As New ComboBox With {
                    .Name = $"field_{field.Key}",
                    .DropDownStyle = ComboBoxStyle.DropDownList,
                    .Dock = DockStyle.Fill,
                    .Margin = New Padding(0, 2, 0, 6),
                    .AccessibleName = field.Label
                }
                If Not field.IsRequired Then
                    cmb.Items.Add(New ProjectComboItem("", "(None)"))
                End If
                For Each repo In _repos
                    If repo Is Nothing OrElse String.IsNullOrWhiteSpace(repo.Key) Then Continue For
                    Dim roleSuffix = If(String.IsNullOrWhiteSpace(repo.Role), "", $" ({repo.Role})")
                    cmb.Items.Add(New ProjectComboItem(repo.Key, $"{repo.Key}{roleSuffix}"))
                Next
                SelectDefaultProject(cmb, field)
                AddHandler cmb.SelectedIndexChanged, AddressOf OnProjectPickerChanged
                Return cmb

            Case SkillFieldKind.TicketPicker
                Dim cmb As New ComboBox With {
                    .Name = $"field_{field.Key}",
                    .DropDownStyle = ComboBoxStyle.DropDown,
                    .Dock = DockStyle.Fill,
                    .Margin = New Padding(0, 2, 0, 6),
                    .AccessibleName = field.Label
                }
                If Not String.IsNullOrWhiteSpace(_defaultTicketId) Then
                    cmb.Text = _defaultTicketId
                ElseIf Not String.IsNullOrWhiteSpace(field.DefaultValue) Then
                    cmb.Text = field.DefaultValue
                End If
                _ticketPickers.Add(New KeyValuePair(Of SkillFieldDescriptor, ComboBox)(field, cmb))
                AddHandler cmb.SelectedIndexChanged, AddressOf OnFieldInputChanged
                AddHandler cmb.TextChanged, AddressOf OnFieldInputChanged
                Return cmb

            Case SkillFieldKind.RuntimePicker
                Dim cmb As New ComboBox With {
                    .Name = $"field_{field.Key}",
                    .DropDownStyle = ComboBoxStyle.DropDownList,
                    .Dock = DockStyle.Fill,
                    .Margin = New Padding(0, 2, 0, 6),
                    .AccessibleName = field.Label
                }
                Dim defaultRt = _skill.DefaultRuntime
                If Not String.IsNullOrWhiteSpace(field.DefaultValue) Then
                    Dim parsed As SessionRuntimeKind
                    If SessionRuntimeMetadata.TryParseRuntime(field.DefaultValue, parsed) Then
                        defaultRt = parsed
                    End If
                End If
                Dim selectedIdx = 0
                Dim runtimes As SessionRuntimeKind() = {
                    SessionRuntimeKind.Claude,
                    SessionRuntimeKind.Codex,
                    SessionRuntimeKind.Gemini,
                    SessionRuntimeKind.Antigravity,
                    SessionRuntimeKind.RobotPass
                }
                For idx = 0 To runtimes.Length - 1
                    cmb.Items.Add(New RuntimeComboItem(runtimes(idx)))
                    If runtimes(idx) = defaultRt Then selectedIdx = idx
                Next
                If cmb.Items.Count > 0 Then cmb.SelectedIndex = selectedIdx
                AddHandler cmb.SelectedIndexChanged, AddressOf OnFieldInputChanged
                Return cmb

            Case SkillFieldKind.ChoicePicker
                Dim cmb As New ComboBox With {
                    .Name = $"field_{field.Key}",
                    .DropDownStyle = ComboBoxStyle.DropDownList,
                    .Dock = DockStyle.Fill,
                    .Margin = New Padding(0, 2, 0, 6),
                    .AccessibleName = field.Label
                }
                Dim selectedIdx = 0
                If field.Options IsNot Nothing Then
                    For idx = 0 To field.Options.Count - 1
                        Dim opt = field.Options(idx)
                        If opt Is Nothing Then Continue For
                        Dim text = If(Not String.IsNullOrWhiteSpace(opt.Label), opt.Label, opt.Value)
                        cmb.Items.Add(New ChoiceComboItem(opt.Value, text))
                        If String.Equals(opt.Value, field.DefaultValue, StringComparison.OrdinalIgnoreCase) Then
                            selectedIdx = cmb.Items.Count - 1
                        End If
                    Next
                End If
                If cmb.Items.Count > 0 Then cmb.SelectedIndex = selectedIdx
                AddHandler cmb.SelectedIndexChanged, AddressOf OnFieldInputChanged
                Return cmb

            Case SkillFieldKind.Toggle
                Dim isChecked = String.Equals(field.DefaultValue, "true", StringComparison.OrdinalIgnoreCase) OrElse
                                String.Equals(field.DefaultValue, "yes", StringComparison.OrdinalIgnoreCase) OrElse
                                String.Equals(field.DefaultValue, "1", StringComparison.OrdinalIgnoreCase)
                Dim chk As New CheckBox With {
                    .Name = $"field_{field.Key}",
                    .Text = If(Not String.IsNullOrWhiteSpace(field.HelpText), field.HelpText, "Enable"),
                    .Checked = isChecked,
                    .AutoSize = True,
                    .Margin = New Padding(0, 4, 0, 6),
                    .AccessibleName = field.Label
                }
                AddHandler chk.CheckedChanged, AddressOf OnFieldInputChanged
                Return chk

            Case Else
                Dim txt As New TextBox With {
                    .Name = $"field_{field.Key}",
                    .Text = If(field.DefaultValue, ""),
                    .PlaceholderText = If(field.Placeholder, ""),
                    .Dock = DockStyle.Fill,
                    .Margin = New Padding(0, 2, 0, 6),
                    .AccessibleName = field.Label
                }
                AddHandler txt.TextChanged, AddressOf OnFieldInputChanged
                Return txt
        End Select
    End Function

    Private Sub SelectDefaultProject(cmb As ComboBox, field As SkillFieldDescriptor)
        If cmb.Items.Count = 0 Then Return
        Dim targetKey = If(Not String.IsNullOrWhiteSpace(_defaultRepoKey), _defaultRepoKey, If(field.DefaultValue, "").Trim())
        If targetKey.Length = 0 AndAlso Not String.IsNullOrWhiteSpace(_skill.CanonicalRepoRoleRequired) Then
            For Each r In _repos
                If r IsNot Nothing AndAlso String.Equals(r.Role, _skill.CanonicalRepoRoleRequired, StringComparison.OrdinalIgnoreCase) Then
                    targetKey = r.Key
                    Exit For
                End If
            Next
        End If
        If targetKey.Length > 0 Then
            For i = 0 To cmb.Items.Count - 1
                Dim item = TryCast(cmb.Items(i), ProjectComboItem)
                If item IsNot Nothing AndAlso String.Equals(item.RepoKey, targetKey, StringComparison.OrdinalIgnoreCase) Then
                    cmb.SelectedIndex = i
                    Return
                End If
            Next
        End If
        cmb.SelectedIndex = 0
    End Sub

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)
        UiState.ClampDialogToWorkingArea(Me)

        If Not _themeSubscribed Then
            AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
            _themeSubscribed = True
        End If

        ApplyCardTheme()
        ScheduleAvailabilityRefresh()
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        If _availDebounceTimer IsNot Nothing Then
            _availDebounceTimer.Stop()
            RemoveHandler _availDebounceTimer.Tick, AddressOf OnAvailabilityDebounceTick
            _availDebounceTimer.Dispose()
            _availDebounceTimer = Nothing
        End If
        CancelAvailabilityProbe()

        If _themeSubscribed Then
            RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
            _themeSubscribed = False
        End If

        If _titleFont IsNot Nothing Then
            _titleFont.Dispose()
            _titleFont = Nothing
        End If
        If _boldFont IsNot Nothing Then
            _boldFont.Dispose()
            _boldFont = Nothing
        End If
        If _tip IsNot Nothing Then
            _tip.Dispose()
            _tip = Nothing
        End If

        MyBase.OnFormClosed(e)
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        If InvokeRequired Then
            BeginInvoke(New MethodInvoker(AddressOf ApplyCardTheme))
        Else
            ApplyCardTheme()
        End If
    End Sub

    Private Sub ApplyCardTheme()
        If IsDisposed Then Return
        ThemeService.ApplyTheme(Me)

        Dim p = ThemeService.Palette
        Dim dark = ThemeService.IsDark
        lblSkillSummary.ForeColor = p.TextMuted
        pnlDestination.BackColor = p.SurfaceRaised
        txtPreview.BackColor = p.SurfaceSunken
        txtPreview.ForeColor = p.TextPrimary
        lblInlineStatus.ForeColor = p.TextMuted

        ApplySafetyBannerColors(dark)
        ApplyUnavailableBannerColors(dark)
    End Sub

    Private Sub ApplySafetyBannerColors(dark As Boolean)
        If Not pnlSafetyBanner.Visible Then Return
        Dim isDestructive = (_lastPreview IsNot Nothing AndAlso _lastPreview.SafetyKind = PaletteSafetyKind.DestructiveOneWay)
        pnlSafetyBanner.BackColor = If(isDestructive,
                                       If(dark, DestructiveBannerDarkBack, DestructiveBannerLightBack),
                                       If(dark, ConfirmBannerDarkBack, ConfirmBannerLightBack))
        lblSafetyWarning.ForeColor = If(isDestructive,
                                        If(dark, DestructiveBannerDarkFore, DestructiveBannerLightFore),
                                        If(dark, ConfirmBannerDarkFore, ConfirmBannerLightFore))
        chkConfirmSafety.ForeColor = lblSafetyWarning.ForeColor
    End Sub

    Private Sub ApplyUnavailableBannerColors(dark As Boolean)
        If Not pnlUnavailableBanner.Visible Then Return
        pnlUnavailableBanner.BackColor = If(dark, UnavailableBannerDarkBack, UnavailableBannerLightBack)
        lblUnavailableReason.ForeColor = If(dark, UnavailableBannerDarkFore, UnavailableBannerLightFore)
    End Sub

    Private Sub OnProjectPickerChanged(sender As Object, e As EventArgs)
        If _suppressFieldEvents Then Return
        RefreshDependentTicketPickers()
        RefreshPreviewAndGuardrails()
        ScheduleAvailabilityRefresh()
    End Sub

    Private Sub OnFieldInputChanged(sender As Object, e As EventArgs)
        If _suppressFieldEvents Then Return
        RefreshPreviewAndGuardrails()
        ScheduleAvailabilityRefresh()
    End Sub

    Private Sub OnConfirmSafetyChanged(sender As Object, e As EventArgs)
        If _suppressFieldEvents Then Return
        RefreshPreviewAndGuardrails()
    End Sub

    Private Sub OnSwitchProviderClick(sender As Object, e As EventArgs)
        If _lastAvailability Is Nothing OrElse Not _lastAvailability.SuggestedRuntime.HasValue Then Return
        Dim suggested = _lastAvailability.SuggestedRuntime.Value
        Dim ctrl As Control = Nothing
        If _fieldControls.TryGetValue("runtime", ctrl) Then
            Dim cmb = TryCast(ctrl, ComboBox)
            If cmb IsNot Nothing Then
                For i = 0 To cmb.Items.Count - 1
                    Dim item = TryCast(cmb.Items(i), RuntimeComboItem)
                    If item IsNot Nothing AndAlso item.Runtime = suggested Then
                        cmb.SelectedIndex = i
                        Exit For
                    End If
                Next
            End If
        End If
    End Sub

    Private Sub RefreshDependentTicketPickers()
        If _ticketPickers.Count = 0 Then Return
        Dim selectedRepo = ReadSelectedProjectKey()
        Dim tickets = LoadTicketsForProject(selectedRepo)

        _suppressFieldEvents = True
        Try
            For Each pair In _ticketPickers
                Dim cmb = pair.Value
                Dim prevText = If(cmb.Text, "").Trim()
                cmb.Items.Clear()
                For Each t In tickets
                    If t Is Nothing OrElse String.IsNullOrWhiteSpace(t.TicketId) Then Continue For
                    cmb.Items.Add(t.TicketId)
                Next
                If prevText.Length > 0 Then
                    cmb.Text = prevText
                ElseIf _defaultTicketId.Length > 0 AndAlso cmb.Items.Contains(_defaultTicketId) Then
                    cmb.Text = _defaultTicketId
                End If
            Next
        Finally
            _suppressFieldEvents = False
        End Try
    End Sub

    Private Function LoadTicketsForProject(repoKey As String) As IReadOnlyList(Of PaletteItem)
        If String.IsNullOrWhiteSpace(repoKey) Then Return New List(Of PaletteItem)()
        If _ticketsProvider IsNot Nothing Then
            Try
                Dim supplied = _ticketsProvider(repoKey)
                If supplied IsNot Nothing Then Return supplied
            Catch
                Return New List(Of PaletteItem)()
            End Try
        End If

        Try
            Dim idxSvc As New PaletteIndexService()
            Dim allTickets = idxSvc.BuildCategory(PaletteCategory.OpenTickets, includeArchived:=False)
            Dim filtered As New List(Of PaletteItem)()
            For Each t In allTickets
                If t IsNot Nothing AndAlso Not t.IsArchived AndAlso
                   String.Equals(t.RepoKey, repoKey, StringComparison.OrdinalIgnoreCase) Then
                    filtered.Add(t)
                End If
            Next
            Return filtered
        Catch
            Return New List(Of PaletteItem)()
        End Try
    End Function

    Private Function BuildCurrentRequest() As SkillLaunchRequest
        Dim values As New Dictionary(Of String, String)(StringComparer.OrdinalIgnoreCase)
        Dim selectedRuntime = _skill.DefaultRuntime
        Dim repoKey = ""
        Dim ticketId = ""
        Dim remarks = ""

        For Each kv As KeyValuePair(Of String, Control) In _fieldControls
            Dim key = kv.Key
            Dim ctrl = kv.Value
            Dim val = ReadControlValue(ctrl)
            values(key) = val

            Select Case key.ToLowerInvariant()
                Case "project", "repokey"
                    repoKey = val
                Case "ticket", "ticketid"
                    ticketId = val
                Case "remarks", "prompt"
                    remarks = val
                Case "runtime"
                    Dim parsed As SessionRuntimeKind
                    If SessionRuntimeMetadata.TryParseRuntime(val, parsed) Then
                        selectedRuntime = parsed
                    End If
            End Select
        Next

        Dim repoPath = ""
        If repoKey.Length > 0 Then
            For Each r In _repos
                If r IsNot Nothing AndAlso String.Equals(r.Key, repoKey, StringComparison.OrdinalIgnoreCase) Then
                    repoPath = If(r.Path, "")
                    Exit For
                End If
            Next
        End If

        Return New SkillLaunchRequest With {
            .SkillId = _skill.Id,
            .FieldValues = values,
            .RepoKey = repoKey,
            .RepoPath = repoPath,
            .TicketId = ticketId,
            .Remarks = remarks,
            .Runtime = selectedRuntime,
            .PreferExternalTerminal = chkPopOutExternal.Checked,
            .ExplicitConfirmed = chkConfirmSafety.Checked
        }
    End Function

    Private Sub RefreshPreviewAndGuardrails()
        Dim req As SkillLaunchRequest
        Try
            req = BuildCurrentRequest()
        Catch ex As Exception
            lblInlineStatus.Text = ex.Message
            btnLaunch.Enabled = False
            Return
        End Try

        Dim preview As SkillLaunchPreview
        Try
            preview = _launchService.BuildPreview(_skill, req, _lastAvailability)
        Catch ex As Exception
            txtPreview.Text = $"Could not build preview: {ex.Message}"
            lblInlineStatus.Text = ex.Message
            btnLaunch.Enabled = False
            Me.AcceptButton = Nothing
            Return
        End Try

        ' If effective safety escalated (for example consolidate deploy enabled), reset confirmation.
        If preview.SafetyKind > _lastEffectiveSafety AndAlso chkConfirmSafety.Checked Then
            _suppressFieldEvents = True
            Try
                chkConfirmSafety.Checked = False
            Finally
                _suppressFieldEvents = False
            End Try
            req.ExplicitConfirmed = False
            preview = _launchService.BuildPreview(_skill, req, _lastAvailability)
        End If
        _lastEffectiveSafety = preview.SafetyKind
        _lastPreview = preview

        lblDestination.Text = $"Destination: {preview.DestinationLabel}"
        txtPreview.Text = preview.FullPreviewText

        ' Unavailable banner
        Dim isAvail = (preview.Availability Is Nothing OrElse preview.Availability.IsAvailable)
        pnlUnavailableBanner.Visible = Not isAvail
        If Not isAvail Then
            lblUnavailableReason.Text = If(Not String.IsNullOrWhiteSpace(preview.Availability.MutedReason),
                                           preview.Availability.MutedReason,
                                           "This workflow is currently unavailable.")
            btnSwitchProvider.Visible = preview.Availability.SuggestedRuntime.HasValue
            If btnSwitchProvider.Visible Then
                Dim label = If(Not String.IsNullOrWhiteSpace(preview.Availability.SuggestedProviderLabel),
                               preview.Availability.SuggestedProviderLabel,
                               SessionRuntimeMetadata.GetDisplayName(preview.Availability.SuggestedRuntime.Value))
                btnSwitchProvider.Text = $"Switch to {label}"
            End If
            ApplyUnavailableBannerColors(ThemeService.IsDark)
        End If

        ' Mandatory confirmation banner for ConfirmRequired / DestructiveOneWay
        pnlSafetyBanner.Visible = preview.RequiresExplicitConfirmation
        If preview.RequiresExplicitConfirmation Then
            lblSafetyWarning.Text = If(Not String.IsNullOrWhiteSpace(preview.SafetyWarningBanner),
                                       preview.SafetyWarningBanner,
                                       "Explicit confirmation is required before running this workflow.")
            ApplySafetyBannerColors(ThemeService.IsDark)
            Me.AcceptButton = Nothing
        Else
            Me.AcceptButton = btnLaunch
        End If

        ' Launch enabled strictly when available, required inputs present, and confirmation satisfied
        Dim confirmOk = (Not preview.RequiresExplicitConfirmation) OrElse chkConfirmSafety.Checked
        btnLaunch.Enabled = (Not _launching) AndAlso preview.CanLaunchNow AndAlso confirmOk

        If Not isAvail Then
            lblInlineStatus.Text = "Unavailable - resolve the issue above or switch provider."
        ElseIf preview.MissingRequiredFields.Count > 0 Then
            lblInlineStatus.Text = $"Required: {String.Join(", ", preview.MissingRequiredFields)}"
        ElseIf preview.RequiresExplicitConfirmation AndAlso Not chkConfirmSafety.Checked Then
            lblInlineStatus.Text = "Check the confirmation box above to enable Launch."
        Else
            lblInlineStatus.Text = ""
        End If
    End Sub

    Private Sub ScheduleAvailabilityRefresh()
        If _availDebounceTimer Is Nothing OrElse IsDisposed Then Return
        _availDebounceTimer.Stop()
        _availDebounceTimer.Start()
    End Sub

    Private Async Sub OnAvailabilityDebounceTick(sender As Object, e As EventArgs)
        If _availDebounceTimer IsNot Nothing Then _availDebounceTimer.Stop()
        If IsDisposed Then Return
        Await RefreshAvailabilityAsync()
    End Sub

    Private Sub CancelAvailabilityProbe()
        If _availCts IsNot Nothing Then
            Try
                _availCts.Cancel()
            Catch
            End Try
            _availCts.Dispose()
            _availCts = Nothing
        End If
    End Sub

    Private Async Function RefreshAvailabilityAsync() As Task
        CancelAvailabilityProbe()
        _availSeq += 1
        Dim seq = _availSeq
        Dim req = BuildCurrentRequest()
        _availCts = New CancellationTokenSource()
        Dim token = _availCts.Token

        Try
            Dim avail = Await _launchService.EvaluateAvailabilityAsync(_skill, req, token)
            If IsDisposed OrElse token.IsCancellationRequested OrElse seq <> _availSeq Then Return
            _lastAvailability = If(avail, New SkillAvailabilityResult())
            RefreshPreviewAndGuardrails()
        Catch ex As OperationCanceledException
            ' Superseded by newer input change.
        Catch ex As Exception
            If IsDisposed OrElse seq <> _availSeq Then Return
            lblInlineStatus.Text = $"Availability check failed: {ex.Message}"
        End Try
    End Function

    Private Async Sub OnLaunchButtonClick(sender As Object, e As EventArgs)
        If _launching OrElse IsDisposed Then Return

        Dim req = BuildCurrentRequest()
        If _lastPreview IsNot Nothing AndAlso _lastPreview.RequiresExplicitConfirmation AndAlso Not req.ExplicitConfirmed Then
            lblInlineStatus.Text = "Check the confirmation box above before launching."
            chkConfirmSafety.Focus()
            Return
        End If

        _launching = True
        btnLaunch.Enabled = False
        btnCancel.Enabled = False
        lblInlineStatus.Text = "Launching.."

        Try
            Dim outcome = Await _launchService.LaunchAsync(req, Me, CancellationToken.None)
            If IsDisposed Then Return
            ResultRequest = req
            ResultOutcome = outcome

            If outcome Is Nothing OrElse Not outcome.Launched Then
                Dim err = If(outcome IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(outcome.ErrorMessage),
                             outcome.ErrorMessage,
                             "Could not launch workflow skill.")
                lblInlineStatus.Text = err
                If outcome IsNot Nothing AndAlso outcome.Preview IsNot Nothing Then
                    _lastAvailability = If(outcome.Preview.Availability, _lastAvailability)
                End If
                RefreshPreviewAndGuardrails()
                Return
            End If

            RaiseEvent SkillLaunched(Me, outcome)
            If Me.Modal Then
                Me.DialogResult = DialogResult.OK
            End If
            Me.Close()
        Catch ex As Exception
            If IsDisposed Then Return
            lblInlineStatus.Text = $"Launch failed: {ex.Message}"
        Finally
            _launching = False
            If Not IsDisposed Then
                btnCancel.Enabled = True
                RefreshPreviewAndGuardrails()
            End If
        End Try
    End Sub

    Private Function ReadSelectedProjectKey() As String
        Dim ctrl As Control = Nothing
        If Not _fieldControls.TryGetValue("project", ctrl) Then Return _defaultRepoKey
        Dim cmb = TryCast(ctrl, ComboBox)
        If cmb Is Nothing Then Return _defaultRepoKey
        Dim item = TryCast(cmb.SelectedItem, ProjectComboItem)
        If item IsNot Nothing Then Return item.RepoKey
        Return ""
    End Function

    Private Shared Function ReadControlValue(ctrl As Control) As String
        If ctrl Is Nothing Then Return ""
        If TypeOf ctrl Is CheckBox Then
            Return If(DirectCast(ctrl, CheckBox).Checked, "true", "false")
        End If
        If TypeOf ctrl Is ComboBox Then
            Dim cmb = DirectCast(ctrl, ComboBox)
            If cmb.SelectedItem IsNot Nothing Then
                Dim p = TryCast(cmb.SelectedItem, ProjectComboItem)
                If p IsNot Nothing Then Return p.RepoKey
                Dim c = TryCast(cmb.SelectedItem, ChoiceComboItem)
                If c IsNot Nothing Then Return c.Value
                Dim rt = TryCast(cmb.SelectedItem, RuntimeComboItem)
                If rt IsNot Nothing Then Return rt.Runtime.ToString()
                Return cmb.SelectedItem.ToString().Trim()
            End If
            Return If(cmb.Text, "").Trim()
        End If
        Return If(ctrl.Text, "").Trim()
    End Function

    Private Shared Function SafeLoadRepos() As List(Of RepoInfo)
        Try
            Dim loaded = PortfolioState.GetRepos()
            If loaded IsNot Nothing Then Return loaded
        Catch
        End Try
        Return New List(Of RepoInfo)()
    End Function
End Class
