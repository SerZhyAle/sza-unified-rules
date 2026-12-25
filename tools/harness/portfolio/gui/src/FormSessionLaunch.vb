Option Explicit On
Option Strict On

Imports System.Drawing
Imports System.Linq
Imports System.Threading
Imports System.Windows.Forms

''' <summary>
''' Selective Ticket and Private Project session launch dialog (CANONR-0981).
''' Hosts runtime/preset selection, custom preset save/delete (global or per-project),
''' optional model/effort overrides, custom prompt with hidden-until-registered voice hook
''' (CANONR-0935), per-session robot-yield toggle defaulting to global yieldToOwner,
''' live debounced preflight feedback with Switch/Parallel/Cancel actions, and mandatory
''' confirmation for ConfirmRequired or one-way release/publish workflows.
''' Returns the built request/command/preflight results rather than launching directly,
''' leaving host execution and yield-marker ownership to SessionLauncher (CANONR-0983).
''' </summary>
Public Class FormSessionLaunch
    Inherits Form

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

    Private NotInheritable Class PresetComboItem
        Public ReadOnly Property Preset As SessionPreset
        Public ReadOnly Property DisplayText As String

        Public Sub New(preset As SessionPreset)
            Me.Preset = preset
            If preset.IsBuiltIn Then
                Me.DisplayText = If(preset.Safety = SessionSafetyKind.ConfirmRequired,
                                    $"{preset.Name} (confirmation required)",
                                    preset.Name)
            ElseIf String.IsNullOrWhiteSpace(preset.ProjectKey) Then
                Me.DisplayText = $"{preset.Name} [Custom - Global]"
            Else
                Me.DisplayText = $"{preset.Name} [Custom - {preset.ProjectKey}]"
            End If
        End Sub

        Public Overrides Function ToString() As String
            Return DisplayText
        End Function
    End Class

    Private NotInheritable Class SavePresetDialogResult
        Public Property Name As String = ""
        Public Property ProjectKey As String = ""
        Public Property Safety As SessionSafetyKind = SessionSafetyKind.Routine
    End Class

    Private Const PreflightDebounceMs As Integer = 220

    Private ReadOnly _scope As SessionScopeKind
    Private ReadOnly _repoKey As String
    Private ReadOnly _repoPath As String
    Private ReadOnly _ticketId As String
    Private ReadOnly _ticketTitle As String
    Private ReadOnly _preflightOptions As SessionPreflightOptions
    Private ReadOnly _portfolioRoot As String
    Private ReadOnly _initialDefaultRuntime As SessionRuntimeKind?
    Private ReadOnly _initialDefaultPresetId As String
    Private ReadOnly _initialCustomPrompt As String
    Private ReadOnly _initialHoldRobots As Boolean

    Private _suppressSelectionEvents As Boolean = False
    Private _yieldExplicitlyToggled As Boolean = False
    Private _preflightSeq As Integer = 0
    Private _preflightCts As CancellationTokenSource
    Private _preflightDebounceTimer As System.Windows.Forms.Timer
    Private _currentReport As SessionPreflightReport
    Private _themeSubscribed As Boolean = False

    ' UI controls
    Private lblTargetHeading As Label
    Private lblTargetDetail As Label
    Private cmbRuntime As ComboBox
    Private cmbPreset As ComboBox
    Private btnSavePreset As Button
    Private btnDeletePreset As Button
    Private lblPresetDesc As Label
    Private txtModel As TextBox
    Private cmbEffort As ComboBox
    Private lblModelHint As Label
    Private txtPrompt As TextBox
    Private btnVoiceInput As Button
    Private chkHoldRobots As CheckBox
    Private lblCommandPreview As Label
    Private pnlPreflightBanner As TableLayoutPanel
    Private lblPreflightTitle As Label
    Private lblPreflightBody As Label
    Private pnlPreflightActions As FlowLayoutPanel
    Private btnSwitchProvider As Button
    Private btnProceedParallel As Button
    Private btnBannerCancel As Button
    Private pnlOneWayConfirm As Panel
    Private chkConfirmOneWay As CheckBox
    Private lblInlineStatus As Label
    Private btnCancel As Button
    Private btnLaunch As Button
    Private tipDialog As ToolTip

    Public Event SessionLaunchRequested As EventHandler(Of SessionLaunchRequest)

    Public Property ResultRequest As SessionLaunchRequest
    Public Property ResultPreset As SessionPreset
    Public Property ResultCommand As SessionCommandSpec
    Public Property ResultPreflight As SessionPreflightReport
    Public Property ResultHoldRobots As Boolean
    Public Property ResultExplicitYieldChoice As Boolean
    Public Property ResultPreflightAction As SessionPreflightActionKind = SessionPreflightActionKind.Cancel

    Public Sub New(
        scope As SessionScopeKind,
        repoKey As String,
        repoPath As String,
        Optional ticketId As String = "",
        Optional ticketTitle As String = "",
        Optional preflightOptions As SessionPreflightOptions = Nothing,
        Optional portfolioRoot As String = Nothing,
        Optional defaultRuntime As SessionRuntimeKind? = Nothing,
        Optional defaultPresetId As String = "",
        Optional initialCustomPrompt As String = ""
    )
        _scope = scope
        _repoKey = If(repoKey, "").Trim()
        _repoPath = If(repoPath, "").Trim()
        _ticketId = If(ticketId, "").Trim()
        _ticketTitle = If(ticketTitle, "").Trim()
        _preflightOptions = preflightOptions
        _portfolioRoot = If(portfolioRoot, "").Trim()
        _initialDefaultRuntime = defaultRuntime
        _initialDefaultPresetId = If(defaultPresetId, "").Trim()
        _initialCustomPrompt = If(initialCustomPrompt, "").Trim()
        _initialHoldRobots = ResolveInitialHoldRobots(_portfolioRoot)

        _preflightDebounceTimer = New System.Windows.Forms.Timer() With {
            .Interval = PreflightDebounceMs
        }
        AddHandler _preflightDebounceTimer.Tick, AddressOf OnPreflightDebounceTick

        InitializeComponent()
        PopulateRuntimes()
        LoadPresetsAndSelect(ResolveInitialPresetId())
        ApplyInitialCustomPrompt()
        UpdateTargetLabels()
        UpdateRuntimeFieldState()
        UpdateCommandPreview()
        RefreshVoiceButtonVisibility()
    End Sub

    Public Shared Function CreateForTicket(
        repoKey As String,
        repoPath As String,
        ticketId As String,
        Optional ticketTitle As String = "",
        Optional preflightOptions As SessionPreflightOptions = Nothing,
        Optional portfolioRoot As String = Nothing
    ) As FormSessionLaunch
        Return New FormSessionLaunch(
            SessionScopeKind.Ticket,
            repoKey,
            repoPath,
            ticketId,
            ticketTitle,
            preflightOptions,
            portfolioRoot)
    End Function

    Public Shared Function CreateForProject(
        repoKey As String,
        repoPath As String,
        Optional preflightOptions As SessionPreflightOptions = Nothing,
        Optional portfolioRoot As String = Nothing
    ) As FormSessionLaunch
        Return New FormSessionLaunch(
            SessionScopeKind.Project,
            repoKey,
            repoPath,
            "",
            "",
            preflightOptions,
            portfolioRoot)
    End Function

    Public Shared Function ShouldShowVoiceButton() As Boolean
        Return SessionVoiceInputRegistry.IsRegistered
    End Function

    Public Shared Function CanDeletePreset(preset As SessionPreset) As Boolean
        Return preset IsNot Nothing AndAlso Not preset.IsBuiltIn AndAlso Not SessionPresetStore.IsBuiltInId(preset.Id)
    End Function

    Public Shared Function ResolveInitialHoldRobots(Optional portfolioRoot As String = Nothing) As Boolean
        Return SessionYieldController.GetDefaultYieldToOwner(portfolioRoot)
    End Function

    Public Shared Function ShouldRequireConfirmation(request As SessionLaunchRequest, preset As SessionPreset) As Boolean
        Return SessionPreflightService.RequiresOneWayConfirmation(request, preset)
    End Function

    Public Shared Function CanLaunchWithReport(
        report As SessionPreflightReport,
        oneWayConfirmed As Boolean,
        parallelAccepted As Boolean
    ) As Boolean
        If report Is Nothing Then Return False
        If report.HasBlockingIssues Then Return False
        If report.HasConflict AndAlso (Not report.AllowsParallelProceed OrElse Not parallelAccepted) Then Return False
        If report.RequiresOneWayConfirmation AndAlso Not oneWayConfirmed Then Return False
        Return True
    End Function

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        Me.Text = If(_scope = SessionScopeKind.Ticket, "Start Ticket Session", "New Project Session")
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(740, 690)
        Me.MinimumSize = New Size(640, 560)
        Me.FormBorderStyle = FormBorderStyle.Sizable
        Me.MaximizeBox = True
        Me.MinimizeBox = True
        Me.ShowInTaskbar = True
        Me.StartPosition = FormStartPosition.CenterParent
        Me.Font = New Font("Segoe UI", 9.0F)
        Me.KeyPreview = True
        Me.tipDialog = New ToolTip()

        ' Root table: Header, Form fields, Prompt area, Yield+Preview, Preflight banner, One-way confirm, Bottom bar
        Dim tblRoot As New TableLayoutPanel With {.Name = "tblRoot", .Dock = DockStyle.Fill, .ColumnCount = 1, .RowCount = 7, .Padding = New Padding(16, 12, 16, 12)}
        tblRoot.SuspendLayout()
        tblRoot.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblRoot.RowStyles.Add(New RowStyle(SizeType.AutoSize))        ' 0: Target header
        tblRoot.RowStyles.Add(New RowStyle(SizeType.AutoSize))        ' 1: Runtime, Preset, Model/Effort
        tblRoot.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F)) ' 2: Custom prompt + voice hook
        tblRoot.RowStyles.Add(New RowStyle(SizeType.AutoSize))        ' 3: Hold robots checkbox + command preview
        tblRoot.RowStyles.Add(New RowStyle(SizeType.AutoSize))        ' 4: Live preflight banner
        tblRoot.RowStyles.Add(New RowStyle(SizeType.AutoSize))        ' 5: One-way confirmation row
        tblRoot.RowStyles.Add(New RowStyle(SizeType.AutoSize))        ' 6: Inline status + bottom buttons

        ' --- Row 0: Target header ---
        Dim pnlHeader As New TableLayoutPanel With {.Name = "tblHeader", .Dock = DockStyle.Fill, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .ColumnCount = 1, .RowCount = 2, .Margin = New Padding(0, 0, 0, 8)}
        pnlHeader.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlHeader.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        pnlHeader.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        lblTargetHeading = New Label With {.Name = "lblTargetHeading", .AutoSize = True, .Font = New Font("Segoe UI", 10.5F, FontStyle.Bold), .Margin = New Padding(0, 0, 0, 2)}
        lblTargetDetail = New Label With {.Name = "lblSubTargetDetail", .AutoSize = True, .AutoEllipsis = True, .Dock = DockStyle.Fill, .Margin = New Padding(0, 0, 0, 2)}
        pnlHeader.Controls.Add(lblTargetHeading, 0, 0)
        pnlHeader.Controls.Add(lblTargetDetail, 0, 1)

        ' --- Row 1: Runtime, Preset (+ Save/Delete), Description, Model/Effort ---
        Dim tblFields As New TableLayoutPanel With {.Name = "tblFields", .Dock = DockStyle.Fill, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .ColumnCount = 2, .RowCount = 5, .Margin = New Padding(0, 0, 0, 8)}
        tblFields.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblFields.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        For i = 0 To 4
            tblFields.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        Next

        Dim lblRuntime As New Label With {.Name = "lblRuntime", .Text = "&Runtime:", .AutoSize = True, .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold), .Anchor = AnchorStyles.Left, .Margin = New Padding(0, 0, 14, 8)}
        cmbRuntime = New ComboBox With {.Name = "cmbRuntime", .DropDownStyle = ComboBoxStyle.DropDownList, .Anchor = AnchorStyles.Left Or AnchorStyles.Right, .Margin = New Padding(0, 0, 0, 8), .AccessibleName = "Session runtime selector"}
        AddHandler cmbRuntime.SelectedIndexChanged, AddressOf OnRuntimeChanged

        Dim lblPreset As New Label With {.Name = "lblPreset", .Text = "&Preset:", .AutoSize = True, .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold), .Anchor = AnchorStyles.Left, .Margin = New Padding(0, 0, 14, 6)}
        Dim tblPresetRow As New TableLayoutPanel With {.Name = "tblPresetRow", .Dock = DockStyle.Fill, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .ColumnCount = 3, .RowCount = 1, .Margin = New Padding(0, 0, 0, 6)}
        tblPresetRow.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblPresetRow.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblPresetRow.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblPresetRow.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        cmbPreset = New ComboBox With {.Name = "cmbPreset", .DropDownStyle = ComboBoxStyle.DropDownList, .Anchor = AnchorStyles.Left Or AnchorStyles.Right, .Margin = New Padding(0, 0, 8, 0), .AccessibleName = "Session preset selector"}
        AddHandler cmbPreset.SelectedIndexChanged, AddressOf OnPresetChanged
        btnSavePreset = New Button With {.Name = "btnSavePreset", .Text = "&Save Preset..", .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .MinimumSize = New Size(0, 28), .Padding = New Padding(8, 0, 8, 0), .Margin = New Padding(0, 0, 6, 0), .AccessibleName = "Save custom session preset"}
        AddHandler btnSavePreset.Click, AddressOf BtnSavePreset_Click
        btnDeletePreset = New Button With {.Name = "btnDeletePreset", .Text = "&Delete", .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .MinimumSize = New Size(0, 28), .Padding = New Padding(8, 0, 8, 0), .Margin = Padding.Empty, .Enabled = False, .AccessibleName = "Delete selected custom preset"}
        AddHandler btnDeletePreset.Click, AddressOf BtnDeletePreset_Click

        tblPresetRow.Controls.Add(cmbPreset, 0, 0)
        tblPresetRow.Controls.Add(btnSavePreset, 1, 0)
        tblPresetRow.Controls.Add(btnDeletePreset, 2, 0)
        lblPresetDesc = New Label With {.Name = "lblSubPresetDesc", .AutoSize = True, .Dock = DockStyle.Fill, .Margin = New Padding(0, 0, 0, 8)}

        Dim lblModel As New Label With {.Name = "lblModel", .Text = "&Model:", .AutoSize = True, .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold), .Anchor = AnchorStyles.Left, .Margin = New Padding(0, 0, 14, 4)}
        Dim tblOverrides As New TableLayoutPanel With {.Name = "tblOverrides", .Dock = DockStyle.Fill, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .ColumnCount = 3, .RowCount = 1, .Margin = New Padding(0, 0, 0, 4)}
        tblOverrides.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 60.0F))
        tblOverrides.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblOverrides.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 40.0F))
        tblOverrides.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        txtModel = New TextBox With {.Name = "txtModel", .PlaceholderText = "Optional (default from runtime)", .Anchor = AnchorStyles.Left Or AnchorStyles.Right, .Margin = New Padding(0, 0, 14, 0), .AccessibleName = "Optional model override"}
        AddHandler txtModel.TextChanged, AddressOf OnLiveInputChanged
        Dim lblEffort As New Label With {.Name = "lblEffort", .Text = "&Effort:", .AutoSize = True, .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold), .Anchor = AnchorStyles.Left, .Margin = New Padding(0, 0, 8, 0)}
        cmbEffort = New ComboBox With {.Name = "cmbEffort", .DropDownStyle = ComboBoxStyle.DropDownList, .Anchor = AnchorStyles.Left Or AnchorStyles.Right, .Margin = Padding.Empty, .AccessibleName = "Optional effort override"}
        cmbEffort.Items.AddRange({"(Default)", "low", "medium", "high", "xhigh"})
        cmbEffort.SelectedIndex = 0
        AddHandler cmbEffort.SelectedIndexChanged, AddressOf OnEffortChanged

        tblOverrides.Controls.Add(txtModel, 0, 0)
        tblOverrides.Controls.Add(lblEffort, 1, 0)
        tblOverrides.Controls.Add(cmbEffort, 2, 0)
        lblModelHint = New Label With {.Name = "lblSubModelHint", .AutoSize = True, .Dock = DockStyle.Fill, .Margin = New Padding(0, 0, 0, 2)}

        tblFields.Controls.Add(lblRuntime, 0, 0)
        tblFields.Controls.Add(cmbRuntime, 1, 0)
        tblFields.Controls.Add(lblPreset, 0, 1)
        tblFields.Controls.Add(tblPresetRow, 1, 1)
        tblFields.Controls.Add(lblPresetDesc, 1, 2)
        tblFields.Controls.Add(lblModel, 0, 3)
        tblFields.Controls.Add(tblOverrides, 1, 3)
        tblFields.Controls.Add(lblModelHint, 1, 4)

        ' --- Row 2: Custom prompt + hidden-until-registered SessionVoiceInputHook button ---
        Dim tblPrompt As New TableLayoutPanel With {.Name = "tblPrompt", .Dock = DockStyle.Fill, .ColumnCount = 1, .RowCount = 2, .Margin = New Padding(0, 0, 0, 8)}
        tblPrompt.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblPrompt.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblPrompt.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))

        Dim tblPromptHeader As New TableLayoutPanel With {.Name = "tblPromptHeader", .Dock = DockStyle.Fill, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .ColumnCount = 2, .RowCount = 1, .Margin = New Padding(0, 0, 0, 4)}
        tblPromptHeader.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblPromptHeader.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblPromptHeader.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        Dim lblPrompt As New Label With {.Name = "lblPrompt", .Text = "Custom &prompt (optional unless required by preset):", .AutoSize = True, .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold), .Anchor = AnchorStyles.Left, .Margin = Padding.Empty}
        btnVoiceInput = New Button With {
            .Name = "btnVoiceInput",
            .Text = "🎙 &Voice..",
            .AutoSize = True,
            .AutoSizeMode = AutoSizeMode.GrowAndShrink,
            .MinimumSize = New Size(0, 26),
            .Padding = New Padding(8, 0, 8, 0),
            .Margin = New Padding(8, 0, 0, 0),
            .Visible = ShouldShowVoiceButton(),
            .AccessibleName = "Dictate prompt by voice"
        }
        tipDialog.SetToolTip(btnVoiceInput, "Dictate instructions into the prompt box.")
        AddHandler btnVoiceInput.Click, AddressOf BtnVoiceInput_Click
        tblPromptHeader.Controls.Add(lblPrompt, 0, 0)
        tblPromptHeader.Controls.Add(btnVoiceInput, 1, 0)

        txtPrompt = New TextBox With {.Name = "txtPrompt", .Dock = DockStyle.Fill, .Multiline = True, .AcceptsReturn = True, .WordWrap = True, .ScrollBars = ScrollBars.Vertical, .MinimumSize = New Size(0, 110), .PlaceholderText = "Add extra instructions for this session (optional).", .AccessibleName = "Custom session prompt"}
        AddHandler txtPrompt.TextChanged, AddressOf OnLiveInputChanged
        tblPrompt.Controls.Add(tblPromptHeader, 0, 0)
        tblPrompt.Controls.Add(txtPrompt, 0, 1)

        ' --- Row 3: Yield toggle + command preview ---
        Dim tblOptions As New TableLayoutPanel With {.Name = "tblOptions", .Dock = DockStyle.Fill, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .ColumnCount = 1, .RowCount = 2, .Margin = New Padding(0, 0, 0, 8)}
        tblOptions.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblOptions.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        tblOptions.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        chkHoldRobots = New CheckBox With {.Name = "chkHoldRobots", .Text = "Hold robots on this project while this session runs", .AutoSize = True, .Checked = _initialHoldRobots, .Margin = New Padding(0, 0, 0, 4), .AccessibleName = "Hold robots on this project while this session runs"}
        tipDialog.SetToolTip(chkHoldRobots, "Defaults to the global yieldToOwner setting in repos.json.")
        AddHandler chkHoldRobots.CheckedChanged, AddressOf OnHoldRobotsChanged
        lblCommandPreview = New Label With {.Name = "lblSubCommandPreview", .AutoSize = True, .AutoEllipsis = True, .Dock = DockStyle.Fill, .Font = New Font("Consolas", 8.5F), .Margin = Padding.Empty}
        tblOptions.Controls.Add(chkHoldRobots, 0, 0)
        tblOptions.Controls.Add(lblCommandPreview, 0, 1)

        ' --- Row 4: Live preflight feedback banner ---
        pnlPreflightBanner = New TableLayoutPanel With {.Name = "pnlPreflightBanner", .Dock = DockStyle.Fill, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .ColumnCount = 1, .RowCount = 3, .Padding = New Padding(10, 8, 10, 8), .Margin = New Padding(0, 0, 0, 8)}
        pnlPreflightBanner.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        pnlPreflightBanner.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        pnlPreflightBanner.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        pnlPreflightBanner.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        lblPreflightTitle = New Label With {.Name = "lblPreflightTitle", .Text = "Checking provider, CLI, and active work..", .AutoSize = True, .Font = New Font("Segoe UI", 9.0F, FontStyle.Bold), .Margin = New Padding(0, 0, 0, 2)}
        lblPreflightBody = New Label With {.Name = "lblPreflightBody", .Text = "", .AutoSize = True, .Dock = DockStyle.Fill, .Margin = New Padding(0, 0, 0, 4)}
        pnlPreflightActions = New FlowLayoutPanel With {.Name = "pnlButtons", .Dock = DockStyle.Fill, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .FlowDirection = FlowDirection.LeftToRight, .WrapContents = True, .Visible = False, .Margin = Padding.Empty, .Padding = Padding.Empty}

        btnSwitchProvider = New Button With {.Name = "btnSwitchProvider", .Text = "Switch provider", .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .MinimumSize = New Size(0, 28), .Padding = New Padding(8, 0, 8, 0), .Margin = New Padding(0, 2, 8, 0), .Visible = False, .AccessibleName = "Switch to suggested available provider"}
        AddHandler btnSwitchProvider.Click, AddressOf BtnSwitchProvider_Click
        btnProceedParallel = New Button With {.Name = "btnProceedParallel", .Text = "Proceed in parallel", .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .MinimumSize = New Size(0, 28), .Padding = New Padding(8, 0, 8, 0), .Margin = New Padding(0, 2, 8, 0), .Visible = False, .AccessibleName = "Proceed in parallel"}
        AddHandler btnProceedParallel.Click, AddressOf BtnProceedParallel_Click
        btnBannerCancel = New Button With {.Name = "btnBannerCancel", .Text = "Cancel launch", .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .MinimumSize = New Size(0, 28), .Padding = New Padding(8, 0, 8, 0), .Margin = New Padding(0, 2, 0, 0), .Visible = False, .AccessibleName = "Cancel session launch"}
        AddHandler btnBannerCancel.Click, AddressOf BtnCancel_Click

        pnlPreflightActions.Controls.AddRange({btnSwitchProvider, btnProceedParallel, btnBannerCancel})
        pnlPreflightBanner.Controls.Add(lblPreflightTitle, 0, 0)
        pnlPreflightBanner.Controls.Add(lblPreflightBody, 0, 1)
        pnlPreflightBanner.Controls.Add(pnlPreflightActions, 0, 2)

        ' --- Row 5: Mandatory one-way confirmation row (visible only when ConfirmRequired / release intent) ---
        pnlOneWayConfirm = New Panel With {.Name = "pnlOneWayConfirm", .Dock = DockStyle.Fill, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .Padding = New Padding(10, 6, 10, 6), .Margin = New Padding(0, 0, 0, 8), .Visible = False}
        chkConfirmOneWay = New CheckBox With {.Name = "chkConfirmOneWay", .Text = "I understand this may start a one-way or continuous action and confirm launching it.", .AutoSize = True, .Dock = DockStyle.Fill, .Checked = False, .AccessibleName = "Confirm one-way or continuous launch"}
        AddHandler chkConfirmOneWay.CheckedChanged, AddressOf OnConfirmOneWayChanged
        pnlOneWayConfirm.Controls.Add(chkConfirmOneWay)

        ' --- Row 6: Bottom status + action buttons ---
        Dim tblBottom As New TableLayoutPanel With {.Name = "tblBottom", .Dock = DockStyle.Fill, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .ColumnCount = 2, .RowCount = 1, .Margin = Padding.Empty}
        tblBottom.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        tblBottom.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblBottom.RowStyles.Add(New RowStyle(SizeType.AutoSize))

        lblInlineStatus = New Label With {.Name = "lblInlineStatus", .AutoSize = True, .AutoEllipsis = True, .Dock = DockStyle.Fill, .TextAlign = ContentAlignment.MiddleLeft, .Margin = New Padding(0, 0, 10, 0)}
        Dim pnlButtons As New FlowLayoutPanel With {.Name = "pnlButtons", .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .FlowDirection = FlowDirection.RightToLeft, .WrapContents = False, .Margin = Padding.Empty, .Padding = Padding.Empty}
        btnCancel = New Button With {.Name = "btnCancel", .Text = "Cancel", .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .MinimumSize = New Size(0, 32), .Padding = New Padding(12, 0, 12, 0), .Margin = New Padding(0, 0, 8, 0), .AccessibleName = "Cancel session launch"}
        AddHandler btnCancel.Click, AddressOf BtnCancel_Click
        btnLaunch = New Button With {.Name = "btnLaunch", .Text = "&Launch Session", .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .MinimumSize = New Size(0, 32), .Padding = New Padding(14, 0, 14, 0), .Margin = Padding.Empty, .Font = New Font("Segoe UI", 9.5F, FontStyle.Bold), .Enabled = False, .AccessibleName = "Launch session"}
        AddHandler btnLaunch.Click, AddressOf BtnLaunch_Click

        pnlButtons.Controls.AddRange({btnLaunch, btnCancel})
        tblBottom.Controls.Add(lblInlineStatus, 0, 0)
        tblBottom.Controls.Add(pnlButtons, 1, 0)

        tblRoot.Controls.Add(pnlHeader, 0, 0)
        tblRoot.Controls.Add(tblFields, 0, 1)
        tblRoot.Controls.Add(tblPrompt, 0, 2)
        tblRoot.Controls.Add(tblOptions, 0, 3)
        tblRoot.Controls.Add(pnlPreflightBanner, 0, 4)
        tblRoot.Controls.Add(pnlOneWayConfirm, 0, 5)
        tblRoot.Controls.Add(tblBottom, 0, 6)

        Me.Controls.Add(tblRoot)
        Me.AcceptButton = btnLaunch
        Me.CancelButton = btnCancel

        tblRoot.ResumeLayout(False)
        tblRoot.PerformLayout()
        Me.ResumeLayout(False)
        Me.PerformLayout()
    End Sub

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)
        UiState.ClampDialogToWorkingArea(Me)
        If Not _themeSubscribed Then
            AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
            _themeSubscribed = True
        End If
        ApplyTheme()
        RefreshVoiceButtonVisibility()
        Dim ignoreTask = RunPreflightAsync()
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        If _themeSubscribed Then
            RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
            _themeSubscribed = False
        End If
        CancelPendingPreflight()
        If _preflightDebounceTimer IsNot Nothing Then
            RemoveHandler _preflightDebounceTimer.Tick, AddressOf OnPreflightDebounceTick
            _preflightDebounceTimer.Stop()
            _preflightDebounceTimer.Dispose()
            _preflightDebounceTimer = Nothing
        End If
        tipDialog?.Dispose()
        MyBase.OnFormClosed(e)
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        ApplyTheme()
    End Sub

    Private Sub ApplyTheme()
        ThemeService.ApplyTheme(Me)
        Dim p = ThemeService.Palette

        lblTargetHeading.ForeColor = p.TextPrimary
        lblTargetDetail.ForeColor = p.TextMuted
        lblPresetDesc.ForeColor = p.TextMuted
        lblModelHint.ForeColor = p.TextMuted
        lblCommandPreview.ForeColor = p.TextMuted

        ApplyLaunchButtonTheme(p)
        ApplyPreflightBannerTheme(p)
        ApplyOneWayBannerTheme(p)
    End Sub

    Private Sub ApplyLaunchButtonTheme(p As ThemePalette)
        Dim isOneWay = _currentReport IsNot Nothing AndAlso _currentReport.RequiresOneWayConfirmation
        btnLaunch.FlatStyle = FlatStyle.Flat
        btnLaunch.FlatAppearance.BorderSize = 1
        If isOneWay Then
            btnLaunch.BackColor = p.StatusWarning
            btnLaunch.ForeColor = p.StatusWarningText
            btnLaunch.FlatAppearance.BorderColor = p.StatusWarning
            btnLaunch.FlatAppearance.MouseOverBackColor = p.StatusWarningHover
        Else
            btnLaunch.BackColor = p.Accent
            btnLaunch.ForeColor = p.AccentText
            btnLaunch.FlatAppearance.BorderColor = p.Accent
            btnLaunch.FlatAppearance.MouseOverBackColor = p.AccentHover
        End If

        btnSwitchProvider.FlatStyle = FlatStyle.Flat
        btnSwitchProvider.FlatAppearance.BorderSize = 1
        btnSwitchProvider.BackColor = p.Accent
        btnSwitchProvider.ForeColor = p.AccentText
        btnSwitchProvider.FlatAppearance.BorderColor = p.Accent
        btnSwitchProvider.FlatAppearance.MouseOverBackColor = p.AccentHover

        btnProceedParallel.FlatStyle = FlatStyle.Flat
        btnProceedParallel.FlatAppearance.BorderSize = 1
        btnProceedParallel.BackColor = p.ControlFace
        btnProceedParallel.ForeColor = p.TextPrimary
        btnProceedParallel.FlatAppearance.BorderColor = p.Border
        btnProceedParallel.FlatAppearance.MouseOverBackColor = p.ControlHover
    End Sub

    Private Sub ApplyPreflightBannerTheme(p As ThemePalette)
        Dim bg = p.SurfaceSunken
        Dim titleColor = p.TextPrimary
        Dim bodyColor = p.TextMuted

        If _currentReport IsNot Nothing Then
            If _currentReport.HasBlockingIssues Then
                bg = If(ThemeService.IsDark, Color.FromArgb(62, 26, 28), Color.FromArgb(255, 235, 233))
                titleColor = p.StatusDanger
                bodyColor = p.TextPrimary
            ElseIf _currentReport.RequiresOneWayConfirmation OrElse _currentReport.HasConflict OrElse _currentReport.HasProviderIssue OrElse _currentReport.HasWarnings Then
                bg = If(ThemeService.IsDark, Color.FromArgb(56, 44, 18), Color.FromArgb(255, 248, 224))
                titleColor = p.StatusWarning
                bodyColor = p.TextPrimary
            ElseIf _currentReport.CanLaunchDirectly Then
                bg = If(ThemeService.IsDark, Color.FromArgb(22, 46, 30), Color.FromArgb(230, 248, 235))
                titleColor = p.StatusSuccess
                bodyColor = p.TextPrimary
            End If
        End If

        pnlPreflightBanner.BackColor = bg
        lblPreflightTitle.ForeColor = titleColor
        lblPreflightBody.ForeColor = bodyColor
        pnlPreflightActions.BackColor = bg
    End Sub

    Private Sub ApplyOneWayBannerTheme(p As ThemePalette)
        pnlOneWayConfirm.BackColor = If(ThemeService.IsDark, Color.FromArgb(56, 44, 18), Color.FromArgb(255, 248, 224))
        chkConfirmOneWay.ForeColor = p.TextPrimary
    End Sub

    Public Sub RefreshVoiceButtonVisibility()
        If btnVoiceInput IsNot Nothing Then
            btnVoiceInput.Visible = ShouldShowVoiceButton()
        End If
    End Sub

    Private Sub PopulateRuntimes()
        _suppressSelectionEvents = True
        Try
            cmbRuntime.Items.Clear()
            For Each rt As SessionRuntimeKind In [Enum].GetValues(GetType(SessionRuntimeKind))
                cmbRuntime.Items.Add(New RuntimeComboItem(rt))
            Next
            Dim target = If(_initialDefaultRuntime.HasValue, _initialDefaultRuntime.Value, SessionRuntimeKind.Claude)
            SelectRuntimeInCombo(target)
        Finally
            _suppressSelectionEvents = False
        End Try
    End Sub

    Private Sub SelectRuntimeInCombo(runtime As SessionRuntimeKind)
        For i = 0 To cmbRuntime.Items.Count - 1
            Dim item = TryCast(cmbRuntime.Items(i), RuntimeComboItem)
            If item IsNot Nothing AndAlso item.Runtime = runtime Then
                cmbRuntime.SelectedIndex = i
                Return
            End If
        Next
        If cmbRuntime.Items.Count > 0 Then cmbRuntime.SelectedIndex = 0
    End Sub

    ' A pre-filled custom prompt (post-run failure triage) selects the custom prompt workflow unless the caller named a preset.
    Private Function ResolveInitialPresetId() As String
        If _initialCustomPrompt.Length > 0 AndAlso _initialDefaultPresetId.Length = 0 Then
            Return If(_scope = SessionScopeKind.Ticket, SessionPresetStore.TicketCustomId, SessionPresetStore.ProjectChatId)
        End If
        Return _initialDefaultPresetId
    End Function

    Private Sub ApplyInitialCustomPrompt()
        If _initialCustomPrompt.Length = 0 Then Return
        txtPrompt.Text = _initialCustomPrompt
        txtPrompt.SelectionStart = 0
        txtPrompt.SelectionLength = 0
    End Sub

    Private Sub LoadPresetsAndSelect(preferredPresetId As String)
        Dim previous = _suppressSelectionEvents
        _suppressSelectionEvents = True
        Try
            cmbPreset.Items.Clear()
            Dim presets = SessionPresetStore.GetPresets(_scope, _repoKey, _portfolioRoot)
            Dim selectedIdx = 0
            For i = 0 To presets.Count - 1
                Dim p = presets(i)
                cmbPreset.Items.Add(New PresetComboItem(p))
                If Not String.IsNullOrWhiteSpace(preferredPresetId) AndAlso
                   String.Equals(p.Id, preferredPresetId, StringComparison.OrdinalIgnoreCase) Then
                    selectedIdx = i
                End If
            Next
            If cmbPreset.Items.Count > 0 Then
                cmbPreset.SelectedIndex = selectedIdx
                ApplySelectedPresetMetadata(applyDefaultRuntime:=Not _initialDefaultRuntime.HasValue)
            Else
                btnDeletePreset.Enabled = False
                lblPresetDesc.Text = ""
            End If
        Finally
            _suppressSelectionEvents = previous
        End Try
    End Sub

    Private Sub UpdateTargetLabels()
        If _scope = SessionScopeKind.Ticket Then
            Dim titleSuffix = If(String.IsNullOrWhiteSpace(_ticketTitle), "", $" - {_ticketTitle}")
            lblTargetHeading.Text = $"Ticket {_ticketId}{titleSuffix}"
            lblTargetDetail.Text = $"Project: {_repoKey}  |  Folder: {_repoPath}"
        Else
            lblTargetHeading.Text = $"Project {_repoKey}"
            lblTargetDetail.Text = $"Private interactive session in {_repoPath}"
        End If
    End Sub

    Private Function GetSelectedRuntime() As SessionRuntimeKind
        Dim item = TryCast(cmbRuntime.SelectedItem, RuntimeComboItem)
        If item IsNot Nothing Then Return item.Runtime
        Return SessionRuntimeKind.Claude
    End Function

    Private Function GetSelectedPreset() As SessionPreset
        Dim item = TryCast(cmbPreset.SelectedItem, PresetComboItem)
        If item IsNot Nothing Then Return item.Preset
        Return Nothing
    End Function

    Private Function GetSelectedEffort() As String
        Dim raw = If(cmbEffort.SelectedItem?.ToString(), "").Trim()
        If String.Equals(raw, "(Default)", StringComparison.OrdinalIgnoreCase) Then Return ""
        Return raw
    End Function

    Private Sub ApplySelectedPresetMetadata(applyDefaultRuntime As Boolean)
        Dim preset = GetSelectedPreset()
        btnDeletePreset.Enabled = CanDeletePreset(preset)
        If preset Is Nothing Then
            lblPresetDesc.Text = ""
            txtPrompt.PlaceholderText = "Add extra instructions for this session (optional)."
            Return
        End If

        lblPresetDesc.Text = If(String.IsNullOrWhiteSpace(preset.Description),
                                If(preset.IsBuiltIn, "", "Custom saved preset."),
                                preset.Description)
        If preset.RequiresCustomPrompt Then
            txtPrompt.PlaceholderText = "Required: enter instructions for this session."
        Else
            txtPrompt.PlaceholderText = "Add extra instructions for this session (optional)."
        End If

        If applyDefaultRuntime AndAlso preset.DefaultRuntime.HasValue Then
            SelectRuntimeInCombo(preset.DefaultRuntime.Value)
        End If
        chkConfirmOneWay.Checked = False
    End Sub

    Private Sub UpdateRuntimeFieldState()
        Dim rt = GetSelectedRuntime()
        Dim isRobot = (rt = SessionRuntimeKind.RobotPass)
        txtModel.Enabled = Not isRobot
        cmbEffort.Enabled = Not isRobot AndAlso rt <> SessionRuntimeKind.Gemini
        chkHoldRobots.Enabled = Not isRobot

        If isRobot Then
            lblModelHint.Text = "Robot pass picks its model and effort from agent routing; hold toggle does not apply."
        ElseIf rt = SessionRuntimeKind.Gemini Then
            lblModelHint.Text = "Optional model override. Gemini CLI does not use a separate effort flag."
        Else
            lblModelHint.Text = "Leave blank to use your runtime's default model and effort."
        End If
    End Sub

    Private Function BuildCurrentRequest(Optional confirmedOneWay As Boolean = False) As SessionLaunchRequest
        Dim preset = GetSelectedPreset()
        Dim rt = GetSelectedRuntime()
        Return New SessionLaunchRequest With {
            .Scope = _scope,
            .Runtime = rt,
            .RepoKey = _repoKey,
            .RepoPath = _repoPath,
            .TicketId = _ticketId,
            .TicketTitle = _ticketTitle,
            .PresetId = If(preset IsNot Nothing, preset.Id, ""),
            .PresetName = If(preset IsNot Nothing, preset.Name, ""),
            .CustomPrompt = If(txtPrompt.Text, "").Trim(),
            .ModelOverride = If(txtModel.Text, "").Trim(),
            .EffortOverride = If(rt = SessionRuntimeKind.Gemini OrElse rt = SessionRuntimeKind.RobotPass, "", GetSelectedEffort()),
            .Safety = If(preset IsNot Nothing, preset.Safety, SessionSafetyKind.Routine),
            .ConfirmedOneWay = confirmedOneWay,
            .HoldRobots = If(rt = SessionRuntimeKind.RobotPass, CType(Nothing, Boolean?), CType(chkHoldRobots.Checked, Boolean?))
        }
    End Function

    Private Sub UpdateCommandPreview()
        Try
            Dim req = BuildCurrentRequest()
            Dim cmd = SessionCommandBuilder.BuildLaunch(req, GetSelectedPreset())
            lblCommandPreview.Text = $"Command: {cmd.DisplayCommandLine}"
            tipDialog?.SetToolTip(lblCommandPreview, cmd.DisplayCommandLine)
        Catch ex As Exception
            lblCommandPreview.Text = $"Command preview unavailable: {ex.Message}"
            tipDialog?.SetToolTip(lblCommandPreview, ex.Message)
        End Try
    End Sub

    Private Sub OnRuntimeChanged(sender As Object, e As EventArgs)
        If _suppressSelectionEvents Then Return
        UpdateRuntimeFieldState()
        UpdateCommandPreview()
        SetInlineStatus("", isError:=False)
        Dim ignoreTask = RunPreflightAsync()
    End Sub

    Private Sub OnPresetChanged(sender As Object, e As EventArgs)
        If _suppressSelectionEvents Then Return
        _suppressSelectionEvents = True
        Try
            ApplySelectedPresetMetadata(applyDefaultRuntime:=True)
        Finally
            _suppressSelectionEvents = False
        End Try
        UpdateRuntimeFieldState()
        UpdateCommandPreview()
        SetInlineStatus("", isError:=False)
        Dim ignoreTask = RunPreflightAsync()
    End Sub

    Private Sub OnEffortChanged(sender As Object, e As EventArgs)
        If _suppressSelectionEvents Then Return
        UpdateCommandPreview()
    End Sub

    Private Sub OnHoldRobotsChanged(sender As Object, e As EventArgs)
        If _suppressSelectionEvents Then Return
        _yieldExplicitlyToggled = True
    End Sub

    Private Sub OnConfirmOneWayChanged(sender As Object, e As EventArgs)
        UpdateLaunchControls()
    End Sub

    Private Sub OnLiveInputChanged(sender As Object, e As EventArgs)
        If _suppressSelectionEvents Then Return
        UpdateCommandPreview()
        SetInlineStatus("", isError:=False)
        ScheduleDebouncedPreflight()
    End Sub

    Private Sub ScheduleDebouncedPreflight()
        If _preflightDebounceTimer Is Nothing OrElse IsDisposed Then Return
        _preflightDebounceTimer.Stop()
        _preflightDebounceTimer.Start()
    End Sub

    Private Sub OnPreflightDebounceTick(sender As Object, e As EventArgs)
        If _preflightDebounceTimer IsNot Nothing Then _preflightDebounceTimer.Stop()
        If IsDisposed Then Return
        Dim ignoreTask = RunPreflightAsync()
    End Sub

    Private Sub CancelPendingPreflight()
        If _preflightCts IsNot Nothing Then
            Try
                _preflightCts.Cancel()
            Catch
            End Try
            Try
                _preflightCts.Dispose()
            Catch
            End Try
            _preflightCts = Nothing
        End If
    End Sub

    Private Async Function RunPreflightAsync() As Task
        If IsDisposed OrElse Not IsHandleCreated Then Return
        If _preflightDebounceTimer IsNot Nothing Then _preflightDebounceTimer.Stop()
        CancelPendingPreflight()

        _preflightSeq += 1
        Dim mySeq = _preflightSeq
        Dim cts As New CancellationTokenSource()
        _preflightCts = cts

        Dim req = BuildCurrentRequest(confirmedOneWay:=False)
        Dim preset = GetSelectedPreset()

        lblPreflightTitle.Text = "Checking provider, CLI, and active work.."
        lblPreflightBody.Text = ""
        pnlPreflightActions.Visible = False
        btnSwitchProvider.Visible = False
        btnProceedParallel.Visible = False
        btnBannerCancel.Visible = False
        btnLaunch.Enabled = False

        Dim report As SessionPreflightReport = Nothing
        Try
            report = Await SessionPreflightService.EvaluateAsync(req, preset, _preflightOptions, cts.Token)
        Catch ex As OperationCanceledException
            Return
        Catch ex As Exception
            If IsDisposed OrElse mySeq <> _preflightSeq Then Return
            report = New SessionPreflightReport With {
                .RequestRuntime = req.Runtime,
                .RequestScope = req.Scope,
                .RepoKey = req.RepoKey,
                .TicketId = req.TicketId,
                .SummaryText = $"Preflight check failed: {ex.Message}"
            }
            report.Findings.Add(New SessionPreflightFinding With {
                .Kind = SessionPreflightIssueKind.InvalidRequest,
                .Severity = SessionPreflightSeverity.Blocking,
                .Title = "Preflight check failed",
                .Detail = ex.Message,
                .Source = "preflight"
            })
        End Try

        If IsDisposed OrElse mySeq <> _preflightSeq Then Return
        _currentReport = report
        RenderPreflightReport(report)
        UpdateLaunchControls()
    End Function

    Private Sub RenderPreflightReport(report As SessionPreflightReport)
        If report Is Nothing Then Return
        lblPreflightTitle.Text = If(String.IsNullOrWhiteSpace(report.SummaryText), "Preflight status updated.", report.SummaryText)

        If report.Findings IsNot Nothing AndAlso report.Findings.Count > 0 Then
            Dim lines As New List(Of String)(report.Findings.Count)
            For Each f In report.Findings
                If f Is Nothing Then Continue For
                lines.Add($"- {f.Title}: {f.Detail}")
            Next
            lblPreflightBody.Text = String.Join(Environment.NewLine, lines)
        Else
            lblPreflightBody.Text = "Selected runtime, CLI, and target have no active warnings or conflicts."
        End If

        Dim showSwitch = report.SuggestedRuntime.HasValue
        If showSwitch Then
            Dim sugLabel = If(String.IsNullOrWhiteSpace(report.SuggestedProviderLabel),
                              SessionRuntimeMetadata.GetDisplayName(report.SuggestedRuntime.Value),
                              report.SuggestedProviderLabel)
            btnSwitchProvider.Text = $"Switch to {sugLabel}"
        End If
        btnSwitchProvider.Visible = showSwitch

        Dim showParallel = report.HasConflict AndAlso report.AllowsParallelProceed AndAlso Not report.HasBlockingIssues
        btnProceedParallel.Visible = showParallel

        Dim showBannerCancel = report.HasBlockingIssues OrElse (report.HasConflict AndAlso Not report.AllowsParallelProceed)
        btnBannerCancel.Visible = showBannerCancel

        pnlPreflightActions.Visible = showSwitch OrElse showParallel OrElse showBannerCancel

        pnlOneWayConfirm.Visible = report.RequiresOneWayConfirmation
        If Not report.RequiresOneWayConfirmation AndAlso chkConfirmOneWay.Checked Then
            chkConfirmOneWay.Checked = False
        End If

        Dim p = ThemeService.Palette
        ApplyLaunchButtonTheme(p)
        ApplyPreflightBannerTheme(p)
        ApplyOneWayBannerTheme(p)
    End Sub

    Private Sub UpdateLaunchControls()
        If _currentReport Is Nothing Then
            btnLaunch.Enabled = False
            btnLaunch.Text = "&Launch Session"
            Return
        End If

        If _currentReport.RequiresOneWayConfirmation Then
            btnLaunch.Text = "Confirm & Launch"
        Else
            btnLaunch.Text = "&Launch Session"
        End If

        Dim effectiveParallel = (Not _currentReport.HasConflict) OrElse False
        btnLaunch.Enabled = CanLaunchWithReport(_currentReport, chkConfirmOneWay.Checked, effectiveParallel)
    End Sub

    Private Sub BtnSwitchProvider_Click(sender As Object, e As EventArgs)
        If _currentReport Is Nothing OrElse Not _currentReport.SuggestedRuntime.HasValue Then Return
        Dim target = _currentReport.SuggestedRuntime.Value
        _suppressSelectionEvents = True
        Try
            SelectRuntimeInCombo(target)
        Finally
            _suppressSelectionEvents = False
        End Try
        UpdateRuntimeFieldState()
        UpdateCommandPreview()
        SetInlineStatus($"Switched runtime to {SessionRuntimeMetadata.GetDisplayName(target)}.", isError:=False)
        Dim ignoreTask = RunPreflightAsync()
    End Sub

    Private Sub BtnProceedParallel_Click(sender As Object, e As EventArgs)
        TryExecuteLaunch(parallelAccepted:=True)
    End Sub

    Private Sub BtnLaunch_Click(sender As Object, e As EventArgs)
        TryExecuteLaunch(parallelAccepted:=False)
    End Sub

    Private Sub TryExecuteLaunch(parallelAccepted As Boolean)
        Dim preset = GetSelectedPreset()
        Dim customPromptText = If(txtPrompt.Text, "").Trim()
        If preset IsNot Nothing AndAlso preset.RequiresCustomPrompt AndAlso customPromptText.Length = 0 Then
            SetInlineStatus("Enter instructions in the prompt box for this preset.", isError:=True)
            txtPrompt.Focus()
            Return
        End If

        Dim reqCheck = BuildCurrentRequest(confirmedOneWay:=False)
        Dim mustConfirm = ShouldRequireConfirmation(reqCheck, preset) OrElse
                          (_currentReport IsNot Nothing AndAlso _currentReport.RequiresOneWayConfirmation)
        If mustConfirm AndAlso Not chkConfirmOneWay.Checked Then
            pnlOneWayConfirm.Visible = True
            SetInlineStatus("Tick the confirmation checkbox to launch this one-way or continuous action.", isError:=True)
            chkConfirmOneWay.Focus()
            Return
        End If

        If Not CanLaunchWithReport(_currentReport, chkConfirmOneWay.Checked, parallelAccepted) Then
            SetInlineStatus("Resolve the preflight warning or choose an available action before launching.", isError:=True)
            Return
        End If

        Dim req = BuildCurrentRequest(confirmedOneWay:=mustConfirm AndAlso chkConfirmOneWay.Checked)
        Dim cmd As SessionCommandSpec
        Try
            cmd = SessionCommandBuilder.BuildLaunch(req, preset)
        Catch ex As Exception
            SetInlineStatus($"Could not build launch command: {ex.Message}", isError:=True)
            Return
        End Try

        ResultRequest = req
        ResultPreset = If(preset IsNot Nothing, preset.Clone(), Nothing)
        ResultCommand = cmd
        ResultPreflight = If(_currentReport IsNot Nothing, _currentReport.Clone(), Nothing)
        ResultHoldRobots = chkHoldRobots.Checked
        ResultExplicitYieldChoice = _yieldExplicitlyToggled OrElse (chkHoldRobots.Checked <> _initialHoldRobots)
        If mustConfirm Then
            ResultPreflightAction = SessionPreflightActionKind.ConfirmOneWay
        ElseIf parallelAccepted Then
            ResultPreflightAction = SessionPreflightActionKind.ProceedInParallel
        Else
            ResultPreflightAction = SessionPreflightActionKind.LaunchNow
        End If

        RaiseEvent SessionLaunchRequested(Me, req)
        DialogResult = DialogResult.OK
        Close()
    End Sub

    Private Sub BtnCancel_Click(sender As Object, e As EventArgs)
        ResultPreflightAction = SessionPreflightActionKind.Cancel
        DialogResult = DialogResult.Cancel
        Close()
    End Sub

    Private Async Sub BtnVoiceInput_Click(sender As Object, e As EventArgs)
        Dim hook = SessionVoiceInputRegistry.GetHandler()
        If hook Is Nothing Then
            RefreshVoiceButtonVisibility()
            Return
        End If

        btnVoiceInput.Enabled = False
        Try
            Dim dictated = Await hook.Invoke(Me, txtPrompt.Text)
            If IsDisposed Then Return
            If Not String.IsNullOrWhiteSpace(dictated) Then
                Dim trimmed = dictated.Trim()
                If String.IsNullOrWhiteSpace(txtPrompt.Text) Then
                    txtPrompt.Text = trimmed
                Else
                    txtPrompt.Text = txtPrompt.Text.TrimEnd() & Environment.NewLine & trimmed
                End If
                txtPrompt.SelectionStart = txtPrompt.Text.Length
                txtPrompt.Focus()
            End If
        Catch ex As Exception
            If IsDisposed Then Return
            SetInlineStatus($"Voice input failed: {ex.Message}", isError:=True)
        Finally
            If Not IsDisposed AndAlso btnVoiceInput IsNot Nothing Then
                btnVoiceInput.Enabled = True
            End If
        End Try
    End Sub

    Private Sub BtnSavePreset_Click(sender As Object, e As EventArgs)
        Dim current = GetSelectedPreset()
        Dim saveInput = PromptSaveCustomPreset(current)
        If saveInput Is Nothing Then Return

        Dim rt = GetSelectedRuntime()
        Dim enteredPrompt = If(txtPrompt.Text, "").Trim()
        Dim newPreset As New SessionPreset With {
            .Id = "",
            .Name = saveInput.Name,
            .Description = If(current IsNot Nothing, current.Description, "Custom session preset."),
            .Scope = _scope,
            .Safety = saveInput.Safety,
            .IsBuiltIn = False,
            .ProjectKey = saveInput.ProjectKey,
            .PromptTemplate = If(enteredPrompt.Length > 0, enteredPrompt, If(current IsNot Nothing, current.PromptTemplate, "")),
            .SlashCommand = If(enteredPrompt.Length > 0, "", If(current IsNot Nothing, current.SlashCommand, "")),
            .DefaultRuntime = CType(rt, SessionRuntimeKind?),
            .DefaultModel = If(txtModel.Text, "").Trim(),
            .DefaultEffort = If(rt = SessionRuntimeKind.Gemini OrElse rt = SessionRuntimeKind.RobotPass, "", GetSelectedEffort()),
            .RequiresCustomPrompt = False
        }

        Try
            Dim saved = SessionPresetStore.SaveCustomPreset(newPreset, saveInput.ProjectKey, _portfolioRoot)
            LoadPresetsAndSelect(saved.Id)
            UpdateRuntimeFieldState()
            UpdateCommandPreview()
            SetInlineStatus($"Saved custom preset '{saved.Name}'.", isError:=False)
            Dim ignoreTask = RunPreflightAsync()
        Catch ex As Exception
            SetInlineStatus($"Could not save preset: {ex.Message}", isError:=True)
        End Try
    End Sub

    Private Sub BtnDeletePreset_Click(sender As Object, e As EventArgs)
        Dim current = GetSelectedPreset()
        If Not CanDeletePreset(current) Then
            SetInlineStatus("Built-in presets cannot be deleted.", isError:=True)
            Return
        End If

        Dim confirm = MessageBox.Show(
            Me,
            $"Delete custom preset '{current.Name}'?",
            "Delete Custom Preset",
            MessageBoxButtons.YesNo,
            MessageBoxIcon.Question,
            MessageBoxDefaultButton.Button2)
        If confirm <> DialogResult.Yes Then Return

        Try
            Dim removed = SessionPresetStore.DeleteCustomPreset(current.Id, current.ProjectKey, _portfolioRoot)
            If removed Then
                LoadPresetsAndSelect("")
                UpdateRuntimeFieldState()
                UpdateCommandPreview()
                SetInlineStatus($"Deleted custom preset '{current.Name}'.", isError:=False)
                Dim ignoreTask = RunPreflightAsync()
            Else
                SetInlineStatus($"Preset '{current.Name}' was already removed.", isError:=False)
            End If
        Catch ex As Exception
            SetInlineStatus($"Could not delete preset: {ex.Message}", isError:=True)
        End Try
    End Sub

    Private Function PromptSaveCustomPreset(basePreset As SessionPreset) As SavePresetDialogResult
        Using dlg As New Form()
            dlg.SuspendLayout()
            dlg.Text = "Save Custom Preset"
            dlg.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
            dlg.AutoScaleMode = AutoScaleMode.Font
            dlg.ClientSize = New Size(460, 220)
            dlg.MinimumSize = New Size(380, 200)
            dlg.FormBorderStyle = FormBorderStyle.Sizable
            dlg.MaximizeBox = True
            dlg.MinimizeBox = True
            dlg.StartPosition = FormStartPosition.CenterParent
            dlg.Font = New Font("Segoe UI", 9.0F)

            Dim tbl As New TableLayoutPanel With {.Name = "tblSavePreset", .Dock = DockStyle.Fill, .ColumnCount = 2, .RowCount = 4, .Padding = New Padding(16, 12, 16, 12)}
            tbl.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
            tbl.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))

            Dim lblName As New Label With {.Name = "lblPresetName", .Text = "&Preset name:", .AutoSize = True, .Anchor = AnchorStyles.Left, .Margin = New Padding(0, 0, 12, 8)}
            Dim txtName As New TextBox With {.Name = "txtPresetName", .Anchor = AnchorStyles.Left Or AnchorStyles.Right, .Text = If(basePreset IsNot Nothing AndAlso Not basePreset.IsBuiltIn, basePreset.Name, ""), .PlaceholderText = "For example: Quick triage", .Margin = New Padding(0, 0, 0, 8), .AccessibleName = "Custom preset name"}
            Dim lblScope As New Label With {.Name = "lblPresetScope", .Text = "Save &scope:", .AutoSize = True, .Anchor = AnchorStyles.Left, .Margin = New Padding(0, 0, 12, 8)}
            Dim pnlScope As New FlowLayoutPanel With {.Name = "pnlScope", .Dock = DockStyle.Fill, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .WrapContents = True, .Margin = New Padding(0, 0, 0, 8)}
            Dim rdoGlobal As New RadioButton With {.Name = "rdoGlobal", .Text = "Global (all projects)", .AutoSize = True, .Checked = (basePreset Is Nothing OrElse String.IsNullOrWhiteSpace(basePreset.ProjectKey)), .Margin = New Padding(0, 0, 12, 0)}
            Dim rdoProject As New RadioButton With {.Name = "rdoProject", .Text = $"This project only ({_repoKey})", .AutoSize = True, .Checked = (basePreset IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(basePreset.ProjectKey)), .Enabled = (_repoKey.Length > 0), .Margin = Padding.Empty}
            pnlScope.Controls.AddRange({rdoGlobal, rdoProject})

            Dim chkConfirm As New CheckBox With {.Name = "chkPresetConfirmRequired", .Text = "Require confirmation before launching (one-way action)", .AutoSize = True, .Checked = (basePreset IsNot Nothing AndAlso basePreset.Safety = SessionSafetyKind.ConfirmRequired), .Margin = New Padding(0, 0, 0, 8)}
            Dim pnlBtns As New FlowLayoutPanel With {.Name = "pnlButtons", .Dock = DockStyle.Bottom, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .FlowDirection = FlowDirection.RightToLeft, .WrapContents = False, .Margin = Padding.Empty}
            Dim btnSave As New Button With {.Name = "btnDlgSave", .Text = "&Save", .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .MinimumSize = New Size(0, 30), .Padding = New Padding(12, 0, 12, 0), .Margin = Padding.Empty}
            Dim btnDlgCancel As New Button With {.Name = "btnDlgCancel", .Text = "Cancel", .DialogResult = DialogResult.Cancel, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .MinimumSize = New Size(0, 30), .Padding = New Padding(12, 0, 12, 0), .Margin = New Padding(0, 0, 8, 0)}
            AddHandler btnSave.Click, Sub()
                                          If String.IsNullOrWhiteSpace(txtName.Text) Then
                                              txtName.Focus()
                                              Return
                                          End If
                                          dlg.DialogResult = DialogResult.OK
                                          dlg.Close()
                                      End Sub
            pnlBtns.Controls.AddRange({btnSave, btnDlgCancel})

            tbl.Controls.Add(lblName, 0, 0)
            tbl.Controls.Add(txtName, 1, 0)
            tbl.Controls.Add(lblScope, 0, 1)
            tbl.Controls.Add(pnlScope, 1, 1)
            tbl.Controls.Add(chkConfirm, 1, 2)
            tbl.Controls.Add(pnlBtns, 1, 3)
            dlg.Controls.Add(tbl)
            dlg.AcceptButton = btnSave
            dlg.CancelButton = btnDlgCancel

            dlg.ResumeLayout(False)
            dlg.PerformLayout()
            UiState.ClampDialogToWorkingArea(dlg)
            ThemeService.ApplyTheme(dlg)

            If dlg.ShowDialog(Me) <> DialogResult.OK Then Return Nothing
            Return New SavePresetDialogResult With {
                .Name = txtName.Text.Trim(),
                .ProjectKey = If(rdoProject.Checked, _repoKey, ""),
                .Safety = If(chkConfirm.Checked, SessionSafetyKind.ConfirmRequired, SessionSafetyKind.Routine)
            }
        End Using
    End Function

    Private Sub SetInlineStatus(message As String, isError As Boolean)
        lblInlineStatus.Text = If(message, "")
        lblInlineStatus.ForeColor = If(isError, ThemeService.Palette.StatusDanger, ThemeService.Palette.TextMuted)
        tipDialog?.SetToolTip(lblInlineStatus, If(message, ""))
    End Sub
End Class
