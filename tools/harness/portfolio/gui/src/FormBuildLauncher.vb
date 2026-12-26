Option Explicit On
Option Strict On

Imports System.Globalization
Imports System.Linq
Imports System.Runtime.InteropServices
Imports System.Threading

''' <summary>
''' Dedicated modeless, resizable, DPI-safe Build & Run Launcher window (CANONR-0993).
''' Provides grouped auto-discovered project actions across all 8 platform categories,
''' custom preset CRUD, live color-coded streaming output, resource/lease conflict UX,
''' destructive-command confirmation cards, post-run failure triage, and Recent Runs history.
''' </summary>
Public Class FormBuildLauncher
    Inherits Form
    Implements IManagedWindowLayout

    Public Const WindowKind As String = WindowManager.KindBuildLauncher

    Private Const WM_SETREDRAW As Integer = &HB
    Private Const MaxLiveOutputLines As Integer = 8000
    Private Const DefaultLauncherSplitterRatio As Double = 0.31
    Private Const DefaultHistorySplitterRatio As Double = 0.52

    <DllImport("user32.dll", CharSet:=CharSet.Auto)>
    Private Shared Function SendMessage(hWnd As IntPtr, msg As Integer, wParam As IntPtr, lParam As IntPtr) As IntPtr
    End Function

    ' Console-calibrated foreground colors on dark RichTextBox (#1E1E1E Light / #0D1117 Dark; WCAG AA >= 4.5:1).
    Public Shared ReadOnly OutputErrorColor As Color = Color.FromArgb(255, 123, 114)
    Public Shared ReadOnly OutputWarningColor As Color = Color.FromArgb(227, 179, 65)
    Public Shared ReadOnly OutputSuccessColor As Color = Color.FromArgb(86, 211, 100)
    Public Shared ReadOnly OutputCommandColor As Color = Color.FromArgb(121, 192, 255)

    ' Light and Dark badge color pairs (WCAG AA >= 4.5:1).
    Public Shared ReadOnly PassedBadgeLightFore As Color = Color.FromArgb(17, 99, 41)
    Public Shared ReadOnly PassedBadgeLightBack As Color = Color.FromArgb(218, 251, 225)
    Public Shared ReadOnly PassedBadgeDarkFore As Color = Color.FromArgb(126, 231, 135)
    Public Shared ReadOnly PassedBadgeDarkBack As Color = Color.FromArgb(18, 45, 28)
    Public Shared ReadOnly FailedBadgeLightFore As Color = Color.FromArgb(164, 14, 38)
    Public Shared ReadOnly FailedBadgeLightBack As Color = Color.FromArgb(255, 235, 233)
    Public Shared ReadOnly FailedBadgeDarkFore As Color = Color.FromArgb(255, 161, 152)
    Public Shared ReadOnly FailedBadgeDarkBack As Color = Color.FromArgb(62, 23, 27)
    Public Shared ReadOnly WarnBadgeLightFore As Color = Color.FromArgb(125, 78, 0)
    Public Shared ReadOnly WarnBadgeLightBack As Color = Color.FromArgb(255, 248, 197)
    Public Shared ReadOnly WarnBadgeDarkFore As Color = Color.FromArgb(242, 204, 96)
    Public Shared ReadOnly WarnBadgeDarkBack As Color = Color.FromArgb(56, 42, 14)
    Public Shared ReadOnly RunningBadgeLightFore As Color = Color.FromArgb(5, 80, 174)
    Public Shared ReadOnly RunningBadgeLightBack As Color = Color.FromArgb(221, 244, 255)
    Public Shared ReadOnly RunningBadgeDarkFore As Color = Color.FromArgb(121, 192, 255)
    Public Shared ReadOnly RunningBadgeDarkBack As Color = Color.FromArgb(18, 42, 72)
    Public Shared ReadOnly NeutralBadgeLightFore As Color = Color.FromArgb(66, 74, 83)
    Public Shared ReadOnly NeutralBadgeLightBack As Color = Color.FromArgb(234, 238, 242)
    Public Shared ReadOnly NeutralBadgeDarkFore As Color = Color.FromArgb(201, 209, 217)
    Public Shared ReadOnly NeutralBadgeDarkBack As Color = Color.FromArgb(38, 44, 54)

    Private NotInheritable Class ProjectOption
        Public Property Key As String = ""
        Public Property RepoPath As String = ""
        Public Overrides Function ToString() As String
            Return Key
        End Function
    End Class

    Private ReadOnly _portfolioRoot As String
    Private ReadOnly _instanceKey As String
    Private ReadOnly _coordinator As LauncherResourceCoordinator
    Private ReadOnly _executionService As LauncherExecutionService
    Private ReadOnly _repos As New List(Of RepoInfo)()
    Private ReadOnly _liveLines As New List(Of LauncherLogLine)()
    Private ReadOnly _historyRows As New List(Of LauncherRunRecord)()

    Private _currentRepoKey As String = ""
    Private _currentRepoPath As String = ""
    Private _currentGrouped As New Dictionary(Of LauncherCategory, List(Of LauncherAction))()
    Private _currentPresets As New List(Of LauncherPreset)()
    Private _selectedAction As LauncherAction = Nothing
    Private _selectedPrereq As LauncherPrerequisiteStatus = Nothing
    Private _activeRunId As String = ""
    Private _activeRunStartedUtc As DateTimeOffset = DateTimeOffset.MinValue
    Private _lastResult As LauncherRunResult = Nothing
    Private _currentVerdict As LauncherRunVerdict = LauncherRunVerdict.Idle
    Private _currentExitCode As Integer? = Nothing
    Private _isDeliverable As Boolean = False
    Private _isRunning As Boolean = False
    Private _suppressEvents As Boolean = False
    Private _restoredLauncherSplit As Integer = 0
    Private _restoredHistorySplit As Integer = 0
    Private _themeSubscribed As Boolean = False
    Private _serviceSubscribed As Boolean = False
    Private _prereqCts As CancellationTokenSource = Nothing
    Private _runCts As CancellationTokenSource = Nothing
    Private _elapsedTimer As System.Windows.Forms.Timer = Nothing
    Private _monoFont As Font = Nothing
    Private _boldFont As Font = Nothing
    Private _titleFont As Font = Nothing
    Private _tip As ToolTip = Nothing

    Private pnlTopBar As FlowLayoutPanel
    Private cmbProject As ComboBox
    Private txtSearch As TextBox
    Private btnRefresh, btnNewPreset, btnEditPreset, btnDuplicatePreset, btnDeletePreset As Button
    Private tabMain As TabControl
    Private tabLauncher, tabHistory As TabPage
    Private splitLauncher, splitHistory As SplitContainer
    Private pnlActionsHeader, pnlActionDetail, pnlActionHeader, pnlPrereqBanner, pnlHistoryPreviewHeader, pnlBottom As Panel
    Private lblActionsHeader, lblSelectedAction, lblCommandPreview, lblPrereqSummary, lblPrereqHint As Label
    Private lblVerdictBadge, lblElapsed, lblHistoryPreviewHeader, lblStatus As Label
    Private tvActions As TreeView
    Private tblParams As TableLayoutPanel
    Private txtFlags, txtTargetDevice, txtFlavor As TextBox
    Private pnlRunBar, pnlPostRun, pnlHistoryBar, pnlHistoryActions As FlowLayoutPanel
    Private btnRun, btnRunInDeck, btnCancelRun As Button
    Private prgRun As ProgressBar
    Private rtbOutput, rtbHistoryLog As RichTextBox
    Private btnPostRerun, btnPostCopyLog, btnPostOpenFolder, btnPostDeliver, btnPostCreateBug, btnPostAskAi As Button
    Private chkHistoryAllProjects As CheckBox
    Private btnTogglePin, btnRefreshHistory, btnClose As Button
    Private dgvHistory As DataGridView
    Private btnHistRerun, btnHistCopyLog, btnHistOpenFolder, btnHistDeliver, btnHistCreateBug, btnHistAskAi As Button

    Public Sub New(
        Optional initialRepoKey As String = "",
        Optional portfolioRoot As String = Nothing,
        Optional executionService As LauncherExecutionService = Nothing,
        Optional coordinator As LauncherResourceCoordinator = Nothing)

        _currentRepoKey = If(initialRepoKey, "").Trim()
        _instanceKey = _currentRepoKey
        _portfolioRoot = If(String.IsNullOrWhiteSpace(portfolioRoot), PortfolioState.PortfolioRoot, portfolioRoot.Trim())
        _coordinator = If(coordinator, LauncherResourceCoordinator.DefaultInstance)
        _executionService = If(executionService, New LauncherExecutionService(_coordinator))
        InitializeComponent()
    End Sub

    Public Shared Function GetOutputLineColor(severity As LauncherLogSeverity, p As ThemePalette) As Color
        Select Case severity
            Case LauncherLogSeverity.[Error] : Return OutputErrorColor
            Case LauncherLogSeverity.Warning : Return OutputWarningColor
            Case LauncherLogSeverity.Success : Return OutputSuccessColor
            Case LauncherLogSeverity.Command : Return OutputCommandColor
            Case Else : Return If(p IsNot Nothing, p.ConsoleText, Color.FromArgb(220, 220, 220))
        End Select
    End Function

    Public Shared Function GetVerdictColors(verdict As LauncherRunVerdict, isDark As Boolean) As (Fore As Color, Back As Color)
        Select Case verdict
            Case LauncherRunVerdict.Passed : Return If(isDark, (PassedBadgeDarkFore, PassedBadgeDarkBack), (PassedBadgeLightFore, PassedBadgeLightBack))
            Case LauncherRunVerdict.Failed : Return If(isDark, (FailedBadgeDarkFore, FailedBadgeDarkBack), (FailedBadgeLightFore, FailedBadgeLightBack))
            Case LauncherRunVerdict.Cancelled, LauncherRunVerdict.TimedOut : Return If(isDark, (WarnBadgeDarkFore, WarnBadgeDarkBack), (WarnBadgeLightFore, WarnBadgeLightBack))
            Case LauncherRunVerdict.Running : Return If(isDark, (RunningBadgeDarkFore, RunningBadgeDarkBack), (RunningBadgeLightFore, RunningBadgeLightBack))
            Case Else : Return If(isDark, (NeutralBadgeDarkFore, NeutralBadgeDarkBack), (NeutralBadgeLightFore, NeutralBadgeLightBack))
        End Select
    End Function

    ''' <summary>Applies inline parameter overrides cleanly, rejects inline credentials, and re-runs safety classification.</summary>
    Public Shared Function BuildEffectiveAction(baseAction As LauncherAction, extraFlags As String, targetDeviceOverride As String, flavorOverride As String) As LauncherAction
        If baseAction Is Nothing Then Return Nothing
        Dim flags = If(extraFlags, "").Trim()
        Dim target = If(targetDeviceOverride, "").Trim()
        Dim flavor = If(flavorOverride, "").Trim()
        LauncherCategoryMetadata.AssertNoCredentialTokens(flags, "extra flags")
        LauncherCategoryMetadata.AssertNoCredentialTokens(target, "target device override")
        LauncherCategoryMetadata.AssertNoCredentialTokens(flavor, "flavor override")

        Dim effective = baseAction.Clone()
        If flags.Length > 0 Then
            effective.Arguments = CombineArgString(effective.Arguments, flags)
            effective.CommandLine = If(Not String.IsNullOrWhiteSpace(effective.Executable),
                                       (effective.Executable.Trim() & " " & effective.Arguments).Trim(),
                                       CombineArgString(effective.CommandLine, flags))
        End If
        If target.Length > 0 AndAlso Not String.Equals(target, baseAction.TargetDevice, StringComparison.OrdinalIgnoreCase) Then
            effective.TargetDevice = target
            Dim quotedTarget = If(target.Contains(" "c), $"""{target}""", target)
            If effective.ResourceNeed = LauncherResourceNeed.Stage OrElse effective.ResourceNeed = LauncherResourceNeed.Emulator Then
                Dim flagArg = If(effective.ResourceNeed = LauncherResourceNeed.Stage, $"-Stage {quotedTarget}", $"-Serial {quotedTarget}")
                effective.Arguments = CombineArgString(effective.Arguments, flagArg)
                effective.CommandLine = CombineArgString(effective.CommandLine, flagArg)
            End If
        End If
        If flavor.Length > 0 AndAlso Not String.Equals(flavor, baseAction.Flavor, StringComparison.OrdinalIgnoreCase) Then
            effective.Flavor = flavor
            Dim flavorArg = $"-Flavor {If(flavor.Contains(" "c), $"""{flavor}""", flavor)}"
            effective.Arguments = CombineArgString(effective.Arguments, flavorArg)
            effective.CommandLine = CombineArgString(effective.CommandLine, flavorArg)
        End If
        LauncherSafetyClassifier.ApplyToAction(effective)
        Return effective
    End Function

    Private Shared Function CombineArgString(existing As String, addition As String) As String
        Dim left = If(existing, "").Trim()
        Dim right = If(addition, "").Trim()
        If left.Length = 0 Then Return right
        If right.Length = 0 Then Return left
        Return left & " " & right
    End Function

    Public Sub SelectProject(repoKey As String)
        Dim target = If(repoKey, "").Trim()
        If target.Length = 0 Then Return
        _currentRepoKey = target
        If cmbProject Is Nothing OrElse cmbProject.Items.Count = 0 Then Return
        For i = 0 To cmbProject.Items.Count - 1
            Dim opt = TryCast(cmbProject.Items(i), ProjectOption)
            If opt IsNot Nothing AndAlso String.Equals(opt.Key, target, StringComparison.OrdinalIgnoreCase) Then
                _suppressEvents = True
                Try
                    cmbProject.SelectedIndex = i
                    _currentRepoPath = opt.RepoPath
                Finally
                    _suppressEvents = False
                End Try
                LoadProjectActionsAndHistory()
                Return
            End If
        Next
    End Sub

    Public Sub RequestRefresh()
        If IsDisposed Then Return
        UpdateDeckButtonVisibility()
        ReloadProjects()
        LoadProjectActionsAndHistory()
        SetStatus("Refreshed launcher actions and history.", isError:=False)
    End Sub

    ' ---- Layout & UI construction ----

    Private Sub InitializeComponent()
        Me.SuspendLayout()
        Me.Text = "Build & Run Launcher"
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(1180, 740)
        Me.MinimumSize = New Size(860, 560)
        Me.FormBorderStyle = FormBorderStyle.Sizable
        Me.MaximizeBox = True
        Me.MinimizeBox = True
        Me.ShowInTaskbar = True
        Me.StartPosition = FormStartPosition.CenterScreen
        Me.KeyPreview = True
        Me.Font = New Font("Segoe UI", 9.0F)

        _tip = New ToolTip()
        _monoFont = New Font("Consolas", 9.5F, FontStyle.Regular)
        _boldFont = New Font(Me.Font, FontStyle.Bold)
        _titleFont = New Font("Segoe UI", 10.5F, FontStyle.Bold)

        BuildTopBar()
        BuildTabs()
        BuildBottomBar()

        Me.Controls.Add(tabMain)
        Me.Controls.Add(pnlBottom)
        Me.Controls.Add(pnlTopBar)
        Me.CancelButton = btnClose

        _elapsedTimer = New System.Windows.Forms.Timer With {.Interval = 1000, .Enabled = False}
        AddHandler _elapsedTimer.Tick, AddressOf OnElapsedTick

        Me.ResumeLayout(False)
        Me.PerformLayout()
    End Sub

    Private Sub BuildTopBar()
        pnlTopBar = New FlowLayoutPanel With {.Name = "pnlTopBar", .Dock = DockStyle.Top, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .WrapContents = True, .Padding = New Padding(10, 7, 10, 7), .Margin = Padding.Empty}
        Dim lblProj As New Label With {.Name = "lblProject", .Text = "&Project:", .AutoSize = True, .Margin = New Padding(0, 6, 4, 2)}
        cmbProject = New ComboBox With {.Name = "cmbProject", .DropDownStyle = ComboBoxStyle.DropDownList, .Width = 175, .Margin = New Padding(0, 3, 10, 2), .AccessibleName = "Select project"}
        AddHandler cmbProject.SelectedIndexChanged, AddressOf OnProjectChanged

        txtSearch = New TextBox With {.Name = "txtSearch", .Width = 220, .PlaceholderText = "Filter actions or presets..", .Margin = New Padding(0, 3, 10, 2), .AccessibleName = "Search launcher actions and presets"}
        AddHandler txtSearch.TextChanged, AddressOf OnSearchChanged

        btnRefresh = CreateButton("btnRefresh", "↻ &Refresh", "Refresh projects, actions, prerequisites, and history (F5)")
        AddHandler btnRefresh.Click, Sub() RequestRefresh()
        btnNewPreset = CreateButton("btnNewPreset", "+ &New Preset..", "Create a saved custom launcher preset")
        AddHandler btnNewPreset.Click, AddressOf OnNewPresetClick
        btnEditPreset = CreateButton("btnEditPreset", "&Edit..", "Edit the selected custom preset")
        AddHandler btnEditPreset.Click, AddressOf OnEditPresetClick
        btnDuplicatePreset = CreateButton("btnDuplicatePreset", "D&uplicate", "Duplicate the selected custom preset")
        AddHandler btnDuplicatePreset.Click, AddressOf OnDuplicatePresetClick
        btnDeletePreset = CreateButton("btnDeletePreset", "&Delete", "Delete the selected custom preset")
        AddHandler btnDeletePreset.Click, AddressOf OnDeletePresetClick

        pnlTopBar.Controls.AddRange({lblProj, cmbProject, txtSearch, btnRefresh, btnNewPreset, btnEditPreset, btnDuplicatePreset, btnDeletePreset})
    End Sub

    Private Sub BuildTabs()
        tabMain = New TabControl With {.Name = "tabMain", .Dock = DockStyle.Fill, .AccessibleName = "Build and Run Launcher views"}
        BuildLauncherTab()
        BuildHistoryTab()
        tabMain.TabPages.Add(tabLauncher)
        tabMain.TabPages.Add(tabHistory)
    End Sub

    Private Sub BuildLauncherTab()
        tabLauncher = New TabPage("Launcher") With {.Name = "tabLauncher", .Padding = New Padding(4)}
        splitLauncher = New SplitContainer With {.Name = "splitLauncher", .Orientation = Orientation.Vertical, .Dock = DockStyle.Fill, .SplitterWidth = 5, .Size = New Size(1160, 580), .Panel1MinSize = 230, .Panel2MinSize = 420, .SplitterDistance = 360}

        pnlActionsHeader = New Panel With {.Name = "pnlLeftHeaderLauncherActions", .Dock = DockStyle.Top, .Height = 30, .Padding = New Padding(8, 5, 8, 4)}
        lblActionsHeader = New Label With {.Name = "lblActionsHeader", .Dock = DockStyle.Fill, .Text = "Actions & Custom Presets", .Font = _boldFont, .UseMnemonic = False, .TextAlign = ContentAlignment.MiddleLeft}
        pnlActionsHeader.Controls.Add(lblActionsHeader)

        tvActions = New TreeView With {.Name = "tvActions", .Dock = DockStyle.Fill, .HideSelection = False, .FullRowSelect = True, .ShowLines = True, .ShowPlusMinus = True, .ShowRootLines = True, .BorderStyle = BorderStyle.None, .AccessibleName = "Grouped launcher actions and custom presets"}
        AddHandler tvActions.AfterSelect, AddressOf OnActionSelected
        AddHandler tvActions.NodeMouseDoubleClick, AddressOf OnActionDoubleClick
        AddHandler tvActions.KeyDown, AddressOf OnActionsKeyDown
        splitLauncher.Panel1.Controls.AddRange({tvActions, pnlActionsHeader})

        pnlActionDetail = New Panel With {.Name = "pnlActionDetail", .Dock = DockStyle.Fill, .Padding = New Padding(6, 2, 4, 2)}
        pnlActionHeader = New Panel With {.Name = "pnlActionHeader", .Dock = DockStyle.Top, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .Padding = New Padding(4, 2, 4, 4)}
        lblSelectedAction = New Label With {.Name = "lblSelectedAction", .Dock = DockStyle.Top, .AutoSize = True, .Font = _titleFont, .UseMnemonic = False, .Text = "Select an action or preset"}
        lblCommandPreview = New Label With {.Name = "lblSubCommandPreview", .Dock = DockStyle.Top, .AutoSize = True, .UseMnemonic = False, .Padding = New Padding(0, 2, 0, 2), .Text = "Command preview will appear here."}
        pnlActionHeader.Controls.AddRange({lblCommandPreview, lblSelectedAction})

        pnlPrereqBanner = New Panel With {.Name = "pnlPrereqBanner", .Dock = DockStyle.Top, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .Padding = New Padding(10, 6, 10, 6), .Margin = New Padding(0, 4, 0, 4), .Visible = False}
        lblPrereqSummary = New Label With {.Name = "lblPrereqSummary", .Dock = DockStyle.Top, .AutoSize = True, .Font = _boldFont, .UseMnemonic = False, .Text = ""}
        lblPrereqHint = New Label With {.Name = "lblPrereqHint", .Dock = DockStyle.Top, .AutoSize = True, .UseMnemonic = False, .Padding = New Padding(0, 2, 0, 0), .Text = ""}
        pnlPrereqBanner.Controls.AddRange({lblPrereqHint, lblPrereqSummary})

        tblParams = New TableLayoutPanel With {.Name = "tblParams", .Dock = DockStyle.Top, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .ColumnCount = 6, .RowCount = 1, .Padding = New Padding(2, 4, 2, 4)}
        tblParams.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblParams.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 50.0F))
        tblParams.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblParams.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 28.0F))
        tblParams.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        tblParams.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 22.0F))
        tblParams.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        txtFlags = New TextBox With {.Name = "txtFlags", .Dock = DockStyle.Fill, .PlaceholderText = "Optional flags or arguments..", .Margin = New Padding(0, 0, 8, 0), .AccessibleName = "Extra flags or arguments"}
        txtTargetDevice = New TextBox With {.Name = "txtTargetDevice", .Dock = DockStyle.Fill, .PlaceholderText = "Device or stage..", .Margin = New Padding(0, 0, 8, 0), .AccessibleName = "Target device or stage override"}
        txtFlavor = New TextBox With {.Name = "txtFlavor", .Dock = DockStyle.Fill, .PlaceholderText = "Build flavor..", .Margin = Padding.Empty, .AccessibleName = "Build flavor override"}
        AddHandler txtFlags.TextChanged, AddressOf OnParamOverrideChanged
        AddHandler txtTargetDevice.TextChanged, AddressOf OnParamOverrideChanged
        AddHandler txtFlavor.TextChanged, AddressOf OnParamOverrideChanged
        tblParams.Controls.Add(New Label With {.Name = "lblFlags", .Text = "Flags:", .AutoSize = True, .Anchor = AnchorStyles.Left, .Margin = New Padding(2, 3, 4, 0)}, 0, 0)
        tblParams.Controls.Add(txtFlags, 1, 0)
        tblParams.Controls.Add(New Label With {.Name = "lblTarget", .Text = "Target:", .AutoSize = True, .Anchor = AnchorStyles.Left, .Margin = New Padding(0, 3, 4, 0)}, 2, 0)
        tblParams.Controls.Add(txtTargetDevice, 3, 0)
        tblParams.Controls.Add(New Label With {.Name = "lblFlavor", .Text = "Flavor:", .AutoSize = True, .Anchor = AnchorStyles.Left, .Margin = New Padding(0, 3, 4, 0)}, 4, 0)
        tblParams.Controls.Add(txtFlavor, 5, 0)

        pnlRunBar = New FlowLayoutPanel With {.Name = "pnlRunBar", .Dock = DockStyle.Top, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .WrapContents = True, .Padding = New Padding(2, 4, 2, 6), .Margin = Padding.Empty}
        btnRun = CreateButton("btnRun", "▶ &Run", "Run the selected action or preset")
        AddHandler btnRun.Click, AddressOf OnRunClick
        btnRunInDeck = CreateButton("btnRunInDeck", "Run in &Deck", "Open this run inside a Session Deck tab")
        btnRunInDeck.Visible = LauncherDeckHostRegistry.IsRegistered
        AddHandler btnRunInDeck.Click, AddressOf OnRunInDeckClick
        btnCancelRun = CreateButton("btnCancelRun", "■ &Cancel", "Stop the running command and its child processes")
        btnCancelRun.Enabled = False
        AddHandler btnCancelRun.Click, AddressOf OnCancelRunClick
        lblVerdictBadge = New Label With {.Name = "lblVerdictBadge", .Text = "Idle", .AutoSize = True, .Font = _boldFont, .Padding = New Padding(8, 5, 8, 5), .Margin = New Padding(6, 2, 8, 2), .AccessibleName = "Current run verdict"}
        lblElapsed = New Label With {.Name = "lblElapsed", .Text = "00:00", .AutoSize = True, .Padding = New Padding(2, 6, 6, 2), .Margin = New Padding(0, 2, 6, 2), .AccessibleName = "Elapsed run time"}
        prgRun = New ProgressBar With {.Name = "prgRun", .Width = 140, .Height = 18, .Style = ProgressBarStyle.Continuous, .Minimum = 0, .Maximum = 100, .Value = 0, .Visible = False, .Margin = New Padding(0, 6, 4, 2), .AccessibleName = "Run progress"}
        pnlRunBar.Controls.AddRange({btnRun, btnRunInDeck, btnCancelRun, lblVerdictBadge, lblElapsed, prgRun})

        rtbOutput = New RichTextBox With {.Name = "rtbOutput", .Dock = DockStyle.Fill, .ReadOnly = True, .WordWrap = False, .Font = _monoFont, .BorderStyle = BorderStyle.FixedSingle, .ScrollBars = RichTextBoxScrollBars.Both, .AccessibleName = "Live launcher output"}

        pnlPostRun = New FlowLayoutPanel With {.Name = "pnlPostRun", .Dock = DockStyle.Bottom, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .WrapContents = True, .Padding = New Padding(2, 6, 2, 2), .Margin = Padding.Empty}
        btnPostRerun = CreateButton("btnPostRerun", "↻ Re-run", "Run the last executed action again")
        AddHandler btnPostRerun.Click, AddressOf OnPostRerunClick
        btnPostCopyLog = CreateButton("btnPostCopyLog", "📋 Copy Log", "Copy the current output log to the clipboard")
        AddHandler btnPostCopyLog.Click, AddressOf OnPostCopyLogClick
        btnPostOpenFolder = CreateButton("btnPostOpenFolder", "📂 Open Output Folder", "Open the output or project folder in Explorer")
        AddHandler btnPostOpenFolder.Click, AddressOf OnPostOpenFolderClick
        btnPostDeliver = CreateButton("btnPostDeliver", "📱 Deliver to Phone", "Run build-deliver.ps1 for this project")
        AddHandler btnPostDeliver.Click, AddressOf OnPostDeliverClick
        btnPostCreateBug = CreateButton("btnPostCreateBug", "🐞 Create Bug Ticket from Failure", "Open New Specification pre-filled with this failure and attached log")
        AddHandler btnPostCreateBug.Click, AddressOf OnPostCreateBugClick
        btnPostAskAi = CreateButton("btnPostAskAi", "🤖 Ask an AI Session to Fix This Failure", "Start a project AI session pre-filled with the failure diagnostic prompt")
        AddHandler btnPostAskAi.Click, AddressOf OnPostAskAiClick
        pnlPostRun.Controls.AddRange({btnPostRerun, btnPostCopyLog, btnPostOpenFolder, btnPostDeliver, btnPostCreateBug, btnPostAskAi})

        pnlActionDetail.Controls.AddRange({rtbOutput, pnlPostRun, pnlRunBar, tblParams, pnlPrereqBanner, pnlActionHeader})
        splitLauncher.Panel2.Controls.Add(pnlActionDetail)
        tabLauncher.Controls.Add(splitLauncher)
    End Sub

    Private Sub BuildHistoryTab()
        tabHistory = New TabPage("Recent Runs") With {.Name = "tabHistory", .Padding = New Padding(4)}
        splitHistory = New SplitContainer With {.Name = "splitHistory", .Orientation = Orientation.Horizontal, .Dock = DockStyle.Fill, .SplitterWidth = 5, .Size = New Size(1160, 580), .Panel1MinSize = 150, .Panel2MinSize = 140, .SplitterDistance = 300}

        pnlHistoryBar = New FlowLayoutPanel With {.Name = "pnlHistoryBar", .Dock = DockStyle.Top, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .WrapContents = True, .Padding = New Padding(4), .Margin = Padding.Empty}
        chkHistoryAllProjects = New CheckBox With {.Name = "chkHistoryAllProjects", .Text = "Show all projects", .AutoSize = True, .Margin = New Padding(2, 5, 10, 2), .AccessibleName = "Show recent runs across all projects"}
        AddHandler chkHistoryAllProjects.CheckedChanged, Sub() LoadHistory()
        btnTogglePin = CreateButton("btnTogglePin", "Pin / Unpin", "Pin or unpin the selected run so rotation preserves it")
        AddHandler btnTogglePin.Click, AddressOf OnTogglePinClick
        btnRefreshHistory = CreateButton("btnRefreshHistory", "↻ Refresh History", "Reload saved run history from disk")
        AddHandler btnRefreshHistory.Click, Sub() LoadHistory()
        pnlHistoryBar.Controls.AddRange({chkHistoryAllProjects, btnTogglePin, btnRefreshHistory})

        dgvHistory = New DataGridView With {.Name = "dgvHistory", .Dock = DockStyle.Fill, .ReadOnly = True, .AllowUserToAddRows = False, .AllowUserToDeleteRows = False, .AllowUserToResizeColumns = True, .AllowUserToResizeRows = False, .RowHeadersVisible = False, .SelectionMode = DataGridViewSelectionMode.FullRowSelect, .MultiSelect = False, .AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.None, .BorderStyle = BorderStyle.None, .AccessibleName = "Recent launcher runs"}
        ThemeService.EnableDoubleBuffering(dgvHistory)
        AddHistoryColumn("colHistPin", "Pin", 48)
        AddHistoryColumn("colHistProject", "Project", 110)
        AddHistoryColumn("colHistAction", "Action / Preset", 270)
        AddHistoryColumn("colHistStarted", "Started", 150)
        AddHistoryColumn("colHistDuration", "Duration", 82)
        AddHistoryColumn("colHistVerdict", "Verdict", 104)
        AddHistoryColumn("colHistExit", "Exit", 60)
        Dim actionCol = dgvHistory.Columns("colHistAction")
        If actionCol IsNot Nothing Then
            actionCol.AutoSizeMode = DataGridViewAutoSizeColumnMode.Fill
            actionCol.MinimumWidth = dgvHistory.LogicalToDeviceUnits(140)
        End If
        AddHandler dgvHistory.SelectionChanged, AddressOf OnHistorySelectionChanged
        AddHandler dgvHistory.CellFormatting, AddressOf OnHistoryCellFormatting
        splitHistory.Panel1.Controls.AddRange({dgvHistory, pnlHistoryBar})

        pnlHistoryPreviewHeader = New Panel With {.Name = "pnlLeftHeaderHistoryPreview", .Dock = DockStyle.Top, .Height = 28, .Padding = New Padding(8, 4, 8, 4)}
        lblHistoryPreviewHeader = New Label With {.Name = "lblHistoryPreviewHeader", .Dock = DockStyle.Fill, .Text = "Select a run above to inspect its saved log.", .Font = _boldFont, .AutoEllipsis = True, .UseMnemonic = False, .TextAlign = ContentAlignment.MiddleLeft}
        pnlHistoryPreviewHeader.Controls.Add(lblHistoryPreviewHeader)
        rtbHistoryLog = New RichTextBox With {.Name = "rtbHistoryLog", .Dock = DockStyle.Fill, .ReadOnly = True, .WordWrap = False, .Font = _monoFont, .BorderStyle = BorderStyle.FixedSingle, .ScrollBars = RichTextBoxScrollBars.Both, .AccessibleName = "Selected historical run log preview"}

        pnlHistoryActions = New FlowLayoutPanel With {.Name = "pnlHistoryActions", .Dock = DockStyle.Bottom, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .WrapContents = True, .Padding = New Padding(2, 6, 2, 2), .Margin = Padding.Empty}
        btnHistRerun = CreateButton("btnHistRerun", "↻ Re-run", "Re-run the selected historical command")
        AddHandler btnHistRerun.Click, AddressOf OnHistRerunClick
        btnHistCopyLog = CreateButton("btnHistCopyLog", "📋 Copy Log", "Copy the selected run's saved log")
        AddHandler btnHistCopyLog.Click, AddressOf OnHistCopyLogClick
        btnHistOpenFolder = CreateButton("btnHistOpenFolder", "📂 Open Output Folder", "Open the output or project folder for this run")
        AddHandler btnHistOpenFolder.Click, AddressOf OnHistOpenFolderClick
        btnHistDeliver = CreateButton("btnHistDeliver", "📱 Deliver to Phone", "Deliver build for this run's project")
        AddHandler btnHistDeliver.Click, AddressOf OnHistDeliverClick
        btnHistCreateBug = CreateButton("btnHistCreateBug", "🐞 Create Bug Ticket from Failure", "Create a pre-filled bug ticket from this failed run")
        AddHandler btnHistCreateBug.Click, AddressOf OnHistCreateBugClick
        btnHistAskAi = CreateButton("btnHistAskAi", "🤖 Ask an AI Session to Fix This Failure", "Open an AI session to diagnose this failed run")
        AddHandler btnHistAskAi.Click, AddressOf OnHistAskAiClick
        pnlHistoryActions.Controls.AddRange({btnHistRerun, btnHistCopyLog, btnHistOpenFolder, btnHistDeliver, btnHistCreateBug, btnHistAskAi})

        splitHistory.Panel2.Controls.AddRange({rtbHistoryLog, pnlHistoryActions, pnlHistoryPreviewHeader})
        tabHistory.Controls.Add(splitHistory)
    End Sub

    Private Sub BuildBottomBar()
        pnlBottom = New Panel With {.Name = "pnlBottom", .Dock = DockStyle.Bottom, .Size = New Size(Me.ClientSize.Width, 44), .Padding = New Padding(10, 6, 10, 6)}
        pnlBottom.SuspendLayout()
        lblStatus = New Label With {.Name = "lblStatus", .Dock = DockStyle.Fill, .AutoEllipsis = True, .UseMnemonic = False, .TextAlign = ContentAlignment.MiddleLeft, .Text = "Ready."}
        btnClose = New Button With {.Name = "btnClose", .Text = "Close", .Dock = DockStyle.Right, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .MinimumSize = New Size(90, 30), .Padding = New Padding(12, 0, 12, 0), .AccessibleName = "Close Build and Run Launcher"}
        AddHandler btnClose.Click, Sub() Me.Close()
        pnlBottom.Controls.AddRange({lblStatus, btnClose})
        pnlBottom.ResumeLayout(False)
        pnlBottom.PerformLayout()
    End Sub

    Private Function CreateButton(name As String, text As String, tooltip As String) As Button
        Dim btn As New Button With {.Name = name, .Text = text, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .MinimumSize = New Size(72, 28), .Padding = New Padding(8, 0, 8, 0), .Margin = New Padding(0, 1, 6, 1), .AccessibleRole = AccessibleRole.PushButton, .AccessibleName = text.Replace("&", "").Trim()}
        If _tip IsNot Nothing AndAlso Not String.IsNullOrWhiteSpace(tooltip) Then _tip.SetToolTip(btn, tooltip)
        Return btn
    End Function

    Private Sub AddHistoryColumn(name As String, header As String, width As Integer)
        dgvHistory.Columns.Add(name, header)
        Dim col = dgvHistory.Columns(name)
        col.Width = dgvHistory.LogicalToDeviceUnits(width)
        col.MinimumWidth = dgvHistory.LogicalToDeviceUnits(42)
        col.SortMode = DataGridViewColumnSortMode.NotSortable
    End Sub

    ' ---- Lifecycle & IManagedWindowLayout ----

    Protected Overrides Sub OnLoad(e As EventArgs)
        MyBase.OnLoad(e)
        If Not WindowManager.TryRestoreWindowLayout(Me, WindowKind, _instanceKey) Then
            UiState.ApplyWindowBoundsSafely(Me, Nothing)
        End If
    End Sub

    Public Sub ApplyWindowLayout(layout As WindowLayoutData) Implements IManagedWindowLayout.ApplyWindowLayout
        If layout Is Nothing Then Return
        WindowLayoutStore.ApplyGridColumns(layout, dgvHistory, "dgvHistory", 36)
        WindowLayoutStore.ApplySplitter(layout, splitLauncher, "splitLauncher")
        WindowLayoutStore.ApplySplitter(layout, splitHistory, "splitHistory")
        If layout.SplitterDistances IsNot Nothing Then
            Dim sLauncher As Integer = 0
            If layout.SplitterDistances.TryGetValue("splitLauncher", sLauncher) AndAlso sLauncher > 0 Then _restoredLauncherSplit = sLauncher
            Dim sHistory As Integer = 0
            If layout.SplitterDistances.TryGetValue("splitHistory", sHistory) AndAlso sHistory > 0 Then _restoredHistorySplit = sHistory
        End If
        Dim showAll As String = ""
        If layout.ActiveFilters IsNot Nothing AndAlso layout.ActiveFilters.TryGetValue("showAllHistory", showAll) Then
            chkHistoryAllProjects.Checked = (showAll = "1" OrElse String.Equals(showAll, "true", StringComparison.OrdinalIgnoreCase))
        End If
    End Sub

    Public Sub CaptureWindowLayout(layout As WindowLayoutData) Implements IManagedWindowLayout.CaptureWindowLayout
        If layout Is Nothing Then Return
        WindowLayoutStore.CaptureSplitter(layout, splitLauncher, "splitLauncher")
        WindowLayoutStore.CaptureSplitter(layout, splitHistory, "splitHistory")
        WindowLayoutStore.CaptureGridColumns(layout, dgvHistory, "dgvHistory")
        If layout.ActiveFilters Is Nothing Then layout.ActiveFilters = New Dictionary(Of String, String)(StringComparer.Ordinal)
        layout.ActiveFilters("showAllHistory") = If(chkHistoryAllProjects.Checked, "1", "0")
    End Sub

    Protected Overrides Sub OnShown(e As EventArgs)
        MyBase.OnShown(e)
        ApplySplitterDistances()
        ThemeService.ApplyTheme(Me)
        ApplyDynamicTheme()
        If Not _themeSubscribed Then
            AddHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
            _themeSubscribed = True
        End If
        If Not _serviceSubscribed Then
            AddHandler _executionService.LineReceived, AddressOf OnExecutionLineReceived
            AddHandler _executionService.ProgressChanged, AddressOf OnExecutionProgressChanged
            AddHandler _executionService.RunCompleted, AddressOf OnExecutionRunCompleted
            _serviceSubscribed = True
        End If
        ReloadProjects()
        LoadProjectActionsAndHistory()
        UpdateDeckButtonVisibility()
        UpdateActionButtons()
        UpdateHistoryButtons()
    End Sub

    Protected Overrides Sub OnKeyDown(e As KeyEventArgs)
        MyBase.OnKeyDown(e)
        If e.KeyCode = Keys.F5 Then
            RequestRefresh()
            e.Handled = True
        End If
    End Sub

    Protected Overrides Sub OnFormClosing(e As FormClosingEventArgs)
        WindowManager.SaveWindowLayout(Me, WindowKind, _instanceKey)
        If _isRunning AndAlso Not String.IsNullOrWhiteSpace(_activeRunId) Then _executionService.Cancel(_activeRunId)
        MyBase.OnFormClosing(e)
    End Sub

    Protected Overrides Sub OnFormClosed(e As FormClosedEventArgs)
        If _themeSubscribed Then
            RemoveHandler ThemeService.ThemeChanged, AddressOf OnThemeChanged
            _themeSubscribed = False
        End If
        If _serviceSubscribed Then
            RemoveHandler _executionService.LineReceived, AddressOf OnExecutionLineReceived
            RemoveHandler _executionService.ProgressChanged, AddressOf OnExecutionProgressChanged
            RemoveHandler _executionService.RunCompleted, AddressOf OnExecutionRunCompleted
            _serviceSubscribed = False
        End If
        CancelPrereqProbe()
        If _runCts IsNot Nothing Then _runCts.Cancel() : _runCts.Dispose() : _runCts = Nothing
        If _elapsedTimer IsNot Nothing Then _elapsedTimer.Stop() : _elapsedTimer.Dispose() : _elapsedTimer = Nothing
        If _monoFont IsNot Nothing Then _monoFont.Dispose() : _monoFont = Nothing
        If _boldFont IsNot Nothing Then _boldFont.Dispose() : _boldFont = Nothing
        If _titleFont IsNot Nothing Then _titleFont.Dispose() : _titleFont = Nothing
        If _tip IsNot Nothing Then _tip.Dispose() : _tip = Nothing
        MyBase.OnFormClosed(e)
    End Sub

    Private Sub OnThemeChanged(sender As Object, e As EventArgs)
        If IsDisposed Then Return
        ThemeService.ApplyTheme(Me)
        ApplyDynamicTheme()
        ReplayLiveOutput()
        RenderHistoryLogPreview(GetSelectedHistoryRecord())
    End Sub

    Private Sub ApplyDynamicTheme()
        Dim p = ThemeService.Palette
        tvActions.BackColor = If(ThemeService.IsDark, p.SurfaceSunken, p.WindowBackground)
        tvActions.ForeColor = p.TextPrimary
        rtbOutput.BackColor = p.ConsoleBackground
        rtbOutput.ForeColor = p.ConsoleText
        rtbHistoryLog.BackColor = p.ConsoleBackground
        rtbHistoryLog.ForeColor = p.ConsoleText
        ApplyVerdictBadgeTheme()
        ApplyPrereqBannerTheme()
        lblCommandPreview.ForeColor = p.TextMuted
        lblElapsed.ForeColor = p.TextMuted
        dgvHistory.Invalidate()
    End Sub

    Private Sub ApplyVerdictBadgeTheme()
        Dim colors = GetVerdictColors(_currentVerdict, ThemeService.IsDark)
        lblVerdictBadge.ForeColor = colors.Fore
        lblVerdictBadge.BackColor = colors.Back
        Dim label = LauncherCategoryMetadata.GetVerdictDisplayName(_currentVerdict)
        If _currentExitCode.HasValue AndAlso _currentVerdict <> LauncherRunVerdict.Running AndAlso _currentVerdict <> LauncherRunVerdict.Idle Then
            label &= $" (exit {_currentExitCode.Value.ToString(CultureInfo.InvariantCulture)})"
        End If
        lblVerdictBadge.Text = label
    End Sub

    Private Sub ApplyPrereqBannerTheme()
        If _selectedPrereq Is Nothing OrElse _selectedPrereq.IsReady Then
            pnlPrereqBanner.Visible = False
            Return
        End If
        Dim colors = GetVerdictColors(LauncherRunVerdict.Cancelled, ThemeService.IsDark)
        pnlPrereqBanner.BackColor = colors.Back
        lblPrereqSummary.ForeColor = colors.Fore
        lblPrereqHint.ForeColor = colors.Fore
        lblPrereqSummary.Text = _selectedPrereq.Summary
        lblPrereqHint.Text = _selectedPrereq.ResolutionHint
        lblPrereqHint.Visible = Not String.IsNullOrWhiteSpace(_selectedPrereq.ResolutionHint)
        pnlPrereqBanner.Visible = True
    End Sub

    Private Sub ApplySplitterDistances()
        Try
            If splitLauncher.Width > 200 Then
                Dim target = If(_restoredLauncherSplit > 0, _restoredLauncherSplit, CInt(Math.Round(splitLauncher.Width * DefaultLauncherSplitterRatio)))
                Dim maxDist = splitLauncher.Width - splitLauncher.SplitterWidth - splitLauncher.Panel2MinSize
                If maxDist >= splitLauncher.Panel1MinSize Then splitLauncher.SplitterDistance = Math.Max(splitLauncher.Panel1MinSize, Math.Min(maxDist, target))
            End If
            If splitHistory.Height > 200 Then
                Dim target = If(_restoredHistorySplit > 0, _restoredHistorySplit, CInt(Math.Round(splitHistory.Height * DefaultHistorySplitterRatio)))
                Dim maxDist = splitHistory.Height - splitHistory.SplitterWidth - splitHistory.Panel2MinSize
                If maxDist >= splitHistory.Panel1MinSize Then splitHistory.SplitterDistance = Math.Max(splitHistory.Panel1MinSize, Math.Min(maxDist, target))
            End If
        Catch
        End Try
    End Sub

    ' ---- Discovery & filtering ----

    Private Sub ReloadProjects()
        _repos.Clear()
        Try
            _repos.AddRange(PortfolioState.GetRepos())
        Catch
        End Try
        _suppressEvents = True
        Try
            Dim previousKey = _currentRepoKey
            cmbProject.Items.Clear()
            Dim selectedIdx = -1
            For Each r In _repos
                If r Is Nothing OrElse String.IsNullOrWhiteSpace(r.Key) Then Continue For
                cmbProject.Items.Add(New ProjectOption With {.Key = r.Key, .RepoPath = If(r.Path, "")})
                If selectedIdx < 0 AndAlso String.Equals(r.Key, previousKey, StringComparison.OrdinalIgnoreCase) Then selectedIdx = cmbProject.Items.Count - 1
            Next
            If cmbProject.Items.Count > 0 Then
                If selectedIdx < 0 Then selectedIdx = 0
                cmbProject.SelectedIndex = selectedIdx
                Dim opt = DirectCast(cmbProject.Items(selectedIdx), ProjectOption)
                _currentRepoKey = opt.Key
                _currentRepoPath = opt.RepoPath
            Else
                _currentRepoPath = ""
            End If
        Finally
            _suppressEvents = False
        End Try
    End Sub

    Private Sub OnProjectChanged(sender As Object, e As EventArgs)
        If _suppressEvents Then Return
        Dim opt = TryCast(cmbProject.SelectedItem, ProjectOption)
        If opt Is Nothing Then Return
        _currentRepoKey = opt.Key
        _currentRepoPath = opt.RepoPath
        LoadProjectActionsAndHistory()
    End Sub

    Private Sub OnSearchChanged(sender As Object, e As EventArgs)
        PopulateActionTree()
    End Sub

    Private Sub LoadProjectActionsAndHistory()
        _currentGrouped = New Dictionary(Of LauncherCategory, List(Of LauncherAction))()
        _currentPresets = New List(Of LauncherPreset)()
        _isDeliverable = False
        If _currentRepoKey.Length > 0 AndAlso _currentRepoPath.Length > 0 AndAlso Directory.Exists(_currentRepoPath) Then
            Try
                Dim meta = LauncherDiscoveryService.InspectProjectMetadata(_currentRepoPath)
                _isDeliverable = (meta IsNot Nothing AndAlso meta.IsDeliverableProject)
            Catch
            End Try
            Try
                _currentGrouped = LauncherDiscoveryService.DiscoverGrouped(_currentRepoKey, _currentRepoPath, includeCustomPresets:=False, portfolioRoot:=_portfolioRoot)
            Catch
            End Try
        End If
        Try
            _currentPresets = LauncherPresetStore.GetPresets(_currentRepoKey, _portfolioRoot)
        Catch
        End Try
        PopulateActionTree()
        LoadHistory()
        UpdateActionButtons()
    End Sub

    Private Sub PopulateActionTree()
        Dim previousId = If(_selectedAction IsNot Nothing, _selectedAction.Id, "")
        Dim filter = If(txtSearch.Text, "").Trim()
        tvActions.BeginUpdate()
        Try
            tvActions.Nodes.Clear()
            For Each cat In LauncherCategoryMetadata.GetOrderedCategories()
                Dim actions As List(Of LauncherAction) = Nothing
                If Not _currentGrouped.TryGetValue(cat, actions) OrElse actions Is Nothing OrElse actions.Count = 0 Then Continue For
                Dim groupNode As New TreeNode(LauncherCategoryMetadata.GetDisplayName(cat)) With {.Tag = Nothing}
                For Each act In actions
                    If MatchesFilter(act, filter) Then groupNode.Nodes.Add(New TreeNode(act.ToString()) With {.Tag = act})
                Next
                If groupNode.Nodes.Count > 0 Then
                    groupNode.Expand()
                    tvActions.Nodes.Add(groupNode)
                End If
            Next

            Dim presetGroup As New TreeNode("Custom Presets") With {.Tag = Nothing}
            For Each preset In _currentPresets
                If preset Is Nothing Then Continue For
                Dim act = preset.ToLauncherAction(_currentRepoKey, _currentRepoPath)
                If MatchesFilter(act, filter) Then
                    Dim scopeTag = If(preset.Scope = LauncherPresetScope.[Global], " [Global]", "")
                    presetGroup.Nodes.Add(New TreeNode(act.ToString() & scopeTag) With {.Tag = act})
                End If
            Next
            If presetGroup.Nodes.Count > 0 Then
                presetGroup.Expand()
                tvActions.Nodes.Add(presetGroup)
            End If

            Dim nodeToSelect = If(FindActionNodeById(previousId), FindFirstActionNode())
            If nodeToSelect IsNot Nothing Then
                tvActions.SelectedNode = nodeToSelect
            Else
                _selectedAction = Nothing
                _selectedPrereq = Nothing
                lblSelectedAction.Text = If(filter.Length > 0, "No actions match filter", "No actions discovered for this project")
                lblCommandPreview.Text = ""
                ApplyPrereqBannerTheme()
            End If
        Finally
            tvActions.EndUpdate()
        End Try
    End Sub

    Private Shared Function MatchesFilter(act As LauncherAction, filter As String) As Boolean
        If String.IsNullOrWhiteSpace(filter) Then Return True
        Dim q = filter.Trim()
        Return act.Name.IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0 OrElse
               act.CommandLine.IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0 OrElse
               act.Description.IndexOf(q, StringComparison.OrdinalIgnoreCase) >= 0
    End Function

    Private Function FindActionNodeById(actionId As String) As TreeNode
        If String.IsNullOrWhiteSpace(actionId) Then Return Nothing
        For Each grp As TreeNode In tvActions.Nodes
            For Each child As TreeNode In grp.Nodes
                Dim act = TryCast(child.Tag, LauncherAction)
                If act IsNot Nothing AndAlso String.Equals(act.Id, actionId, StringComparison.OrdinalIgnoreCase) Then Return child
            Next
        Next
        Return Nothing
    End Function

    Private Function FindFirstActionNode() As TreeNode
        For Each grp As TreeNode In tvActions.Nodes
            If grp.Nodes.Count > 0 Then Return grp.Nodes(0)
        Next
        Return Nothing
    End Function

    Private Sub OnActionSelected(sender As Object, e As TreeViewEventArgs)
        Dim act = If(e.Node IsNot Nothing, TryCast(e.Node.Tag, LauncherAction), Nothing)
        _selectedAction = act : _selectedPrereq = Nothing
        If act Is Nothing Then
            lblSelectedAction.Text = "Select an action or preset" : lblCommandPreview.Text = ""
            ApplyPrereqBannerTheme() : UpdateActionButtons() : Return
        End If
        _suppressEvents = True
        Try
            txtFlags.Text = "" : txtTargetDevice.Text = If(act.TargetDevice, "") : txtFlavor.Text = If(act.Flavor, "")
        Finally
            _suppressEvents = False
        End Try
        lblSelectedAction.Text = act.Name & If(act.RequireConfirmation, " (confirmation required)", "")
        UpdateCommandPreview() : ApplyPrereqBannerTheme() : UpdateActionButtons()
        Dim ignoreTask = EvaluateSelectedPrerequisitesAsync()
    End Sub
    Private Sub OnActionDoubleClick(sender As Object, e As TreeNodeMouseClickEventArgs)
        If e.Node IsNot Nothing AndAlso TypeOf e.Node.Tag Is LauncherAction AndAlso Not _isRunning Then Dim ignoreTask = RunSelectedActionAsync(preferDeck:=False)
    End Sub
    Private Sub OnActionsKeyDown(sender As Object, e As KeyEventArgs)
        If e.KeyCode = Keys.Enter AndAlso _selectedAction IsNot Nothing AndAlso Not _isRunning Then e.SuppressKeyPress = True : Dim ignoreTask = RunSelectedActionAsync(preferDeck:=False)
    End Sub
    Private Sub OnParamOverrideChanged(sender As Object, e As EventArgs)
        If Not _suppressEvents Then UpdateCommandPreview()
    End Sub
    Private Sub UpdateCommandPreview()
        If _selectedAction Is Nothing Then lblCommandPreview.Text = "" : Return
        Try
            lblCommandPreview.Text = BuildEffectiveAction(_selectedAction, txtFlags.Text, txtTargetDevice.Text, txtFlavor.Text).CommandLine
            lblCommandPreview.ForeColor = ThemeService.Palette.TextMuted
        Catch ex As Exception
            lblCommandPreview.Text = ex.Message : lblCommandPreview.ForeColor = ThemeService.Palette.StatusDanger
        End Try
    End Sub
    Private Sub CancelPrereqProbe()
        If _prereqCts IsNot Nothing Then
            Try : _prereqCts.Cancel() : Catch : End Try
            _prereqCts.Dispose() : _prereqCts = Nothing
        End If
    End Sub

    Private Async Function EvaluateSelectedPrerequisitesAsync() As Task
        CancelPrereqProbe()
        Dim baseAction = _selectedAction
        If baseAction Is Nothing Then Return
        Dim actionId = baseAction.Id
        Dim opts As New LauncherPrerequisiteOptions With {.PortfolioRoot = _portfolioRoot}
        _prereqCts = New CancellationTokenSource()
        Dim token = _prereqCts.Token
        Try
            Dim status = Await LauncherPrerequisiteService.EvaluateAsync(baseAction, opts, forceRefresh:=False, cancellationToken:=token)
            If IsDisposed OrElse token.IsCancellationRequested Then Return
            If _selectedAction Is Nothing OrElse Not String.Equals(_selectedAction.Id, actionId, StringComparison.OrdinalIgnoreCase) Then Return
            _selectedPrereq = status
            ApplyPrereqBannerTheme()
        Catch ex As OperationCanceledException
        Catch
            If IsDisposed Then Return
        End Try
    End Function

    ' ---- Custom Preset CRUD ----

    Private Sub OnNewPresetClick(sender As Object, e As EventArgs)
        Dim seed As New LauncherPreset With {.Scope = If(_currentRepoKey.Length > 0, LauncherPresetScope.Project, LauncherPresetScope.[Global]), .ProjectKey = _currentRepoKey, .Category = If(_selectedAction IsNot Nothing, _selectedAction.Category, LauncherCategory.ProjectScripts), .Command = If(_selectedAction IsNot Nothing, _selectedAction.CommandLine, ""), .TargetDevice = If(txtTargetDevice.Text, "").Trim(), .Flavor = If(txtFlavor.Text, "").Trim()}
        SavePresetFromDialog(seed, isEdit:=False, "Saved")
    End Sub
    Private Sub OnEditPresetClick(sender As Object, e As EventArgs)
        Dim preset = GetSelectedPreset()
        If preset IsNot Nothing Then SavePresetFromDialog(preset, isEdit:=True, "Updated")
    End Sub
    Private Sub SavePresetFromDialog(seed As LauncherPreset, isEdit As Boolean, verb As String)
        Dim result = PromptLauncherPreset(Me, seed, _currentRepoKey, isEdit:=isEdit)
        If result Is Nothing Then Return
        Try
            Dim saved = LauncherPresetStore.SavePreset(result, result.ProjectKey, _portfolioRoot)
            LoadProjectActionsAndHistory()
            Dim node = FindActionNodeById("preset:" & saved.Id)
            If node IsNot Nothing Then tvActions.SelectedNode = node
            SetStatus($"{verb} preset '{saved.Name}'.", isError:=False)
        Catch ex As Exception
            SetStatus($"Could not save preset: {ex.Message}", isError:=True)
        End Try
    End Sub
    Private Sub OnDuplicatePresetClick(sender As Object, e As EventArgs)
        Dim preset = GetSelectedPreset()
        If preset Is Nothing Then Return
        Try
            Dim copy = LauncherPresetStore.DuplicatePreset(preset.Id, "", preset.ProjectKey, _portfolioRoot)
            If copy IsNot Nothing Then
                LoadProjectActionsAndHistory()
                Dim node = FindActionNodeById("preset:" & copy.Id)
                If node IsNot Nothing Then tvActions.SelectedNode = node
                SetStatus($"Duplicated preset as '{copy.Name}'.", isError:=False)
            End If
        Catch ex As Exception
            SetStatus($"Could not duplicate preset: {ex.Message}", isError:=True)
        End Try
    End Sub
    Private Sub OnDeletePresetClick(sender As Object, e As EventArgs)
        Dim preset = GetSelectedPreset()
        If preset Is Nothing Then Return
        If MessageBox.Show(Me, $"Delete custom preset '{preset.Name}'?", "Delete Custom Preset", MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) <> DialogResult.Yes Then Return
        Try
            If LauncherPresetStore.DeletePreset(preset.Id, preset.ProjectKey, _portfolioRoot) Then LoadProjectActionsAndHistory() : SetStatus($"Deleted preset '{preset.Name}'.", isError:=False)
        Catch ex As Exception
            SetStatus($"Could not delete preset: {ex.Message}", isError:=True)
        End Try
    End Sub
    Private Function GetSelectedPreset() As LauncherPreset
        If _selectedAction Is Nothing OrElse Not _selectedAction.IsCustomPreset Then Return Nothing
        Return LauncherPresetStore.GetPresetById(_selectedAction.PresetId, _currentRepoKey, _portfolioRoot)
    End Function

    ' ---- Execution, coordination & confirmation ----

    Private Sub OnRunClick(sender As Object, e As EventArgs)
        Dim ignoreTask = RunSelectedActionAsync(preferDeck:=False)
    End Sub

    Private Sub OnRunInDeckClick(sender As Object, e As EventArgs)
        Dim ignoreTask = RunSelectedActionAsync(preferDeck:=True)
    End Sub

    Private Sub OnCancelRunClick(sender As Object, e As EventArgs)
        If Not String.IsNullOrWhiteSpace(_activeRunId) Then
            _executionService.Cancel(_activeRunId)
            SetStatus("Cancelling run..", isError:=False)
        End If
    End Sub

    Private Async Function RunSelectedActionAsync(preferDeck As Boolean) As Task
        If _isRunning OrElse _selectedAction Is Nothing Then Return
        Dim effective As LauncherAction
        Try
            effective = BuildEffectiveAction(_selectedAction, txtFlags.Text, txtTargetDevice.Text, txtFlavor.Text)
        Catch ex As Exception
            SetStatus(ex.Message, isError:=True)
            Return
        End Try
        Await RunActionAsync(effective, _currentRepoPath, preferDeck)
        If IsDisposed Then Return
    End Function

    Private Async Function RunActionAsync(action As LauncherAction, repoPath As String, preferDeck As Boolean) As Task
        If _isRunning OrElse action Is Nothing Then Return
        Dim safety = LauncherSafetyClassifier.ClassifyAction(action)
        If safety.RequiresConfirmation AndAlso Not ShowConfirmationCard(action, safety) Then
            SetStatus("Launch cancelled.", isError:=False)
            Return
        End If

        Dim resolution = LauncherConflictResolution.None
        If action.ResourceNeed <> LauncherResourceNeed.None Then
            Dim conflict = Await Task.Run(Function() _coordinator.InspectConflict(action))
            If IsDisposed Then Return
            If conflict IsNot Nothing AndAlso conflict.HasConflict Then
                Dim choice = ShowConflictDialog(conflict)
                If choice.Resolution = LauncherConflictResolution.Cancel OrElse choice.Resolution = LauncherConflictResolution.None Then
                    SetStatus("Launch cancelled due to resource conflict.", isError:=False)
                    Return
                End If
                resolution = choice.Resolution
                If choice.Resolution = LauncherConflictResolution.PickAlternativeTarget AndAlso Not String.IsNullOrWhiteSpace(choice.SelectedTarget) Then
                    Dim applied = _coordinator.ApplyConflictResolution(action, conflict, choice.Resolution, choice.SelectedTarget)
                    If applied.UpdatedAction IsNot Nothing Then action = applied.UpdatedAction
                End If
            End If
        End If

        _isRunning = True
        _activeRunId = Guid.NewGuid().ToString("N").Substring(0, 12)
        _activeRunStartedUtc = DateTimeOffset.UtcNow
        _currentVerdict = LauncherRunVerdict.Running
        _currentExitCode = Nothing
        _lastResult = Nothing
        _liveLines.Clear()
        rtbOutput.Clear()
        prgRun.Style = ProgressBarStyle.Marquee
        prgRun.Visible = True
        lblElapsed.Text = "00:00"
        ApplyVerdictBadgeTheme()
        UpdateActionButtons()
        _elapsedTimer.Start()
        SetStatus($"Running {action.Name}..", isError:=False)

        If _runCts IsNot Nothing Then _runCts.Dispose()
        _runCts = New CancellationTokenSource()
        Dim req As New LauncherRunRequest With {.Action = action, .RunId = _activeRunId, .RepoPath = If(repoPath, _currentRepoPath), .PortfolioRoot = _portfolioRoot, .Resolution = resolution, .PreferDeckHost = preferDeck, .SaveHistory = True}
        Dim result As LauncherRunResult = Nothing
        Try
            result = Await _executionService.RunAsync(req, _runCts.Token)
            If IsDisposed Then Return
        Catch ex As Exception
            If IsDisposed Then Return
            SetStatus($"Run failed: {ex.Message}", isError:=True)
        Finally
            If Not IsDisposed Then
                _elapsedTimer.Stop()
                _isRunning = False
                _activeRunId = ""
                prgRun.Visible = False
                prgRun.Style = ProgressBarStyle.Continuous
                If result IsNot Nothing Then
                    _lastResult = result
                    _currentVerdict = result.Verdict
                    _currentExitCode = result.ExitCode
                    SetStatus($"{LauncherCategoryMetadata.GetVerdictDisplayName(result.Verdict)}: {action.Name}" & If(Not String.IsNullOrWhiteSpace(result.Message), $" - {result.Message}", ""), isError:=(result.Verdict = LauncherRunVerdict.Failed))
                End If
                ApplyVerdictBadgeTheme()
                UpdateActionButtons()
                LoadHistory()
            End If
        End Try
    End Function

    Private Sub OnElapsedTick(sender As Object, e As EventArgs)
        If Not _isRunning OrElse _activeRunStartedUtc = DateTimeOffset.MinValue Then Return
        Dim span = DateTimeOffset.UtcNow - _activeRunStartedUtc
        If span.TotalSeconds < 0 Then span = TimeSpan.Zero
        lblElapsed.Text = span.ToString("mm\:ss", CultureInfo.InvariantCulture)
    End Sub

    Private Sub OnExecutionLineReceived(runId As String, line As LauncherLogLine)
        If line Is Nothing OrElse Not String.Equals(runId, _activeRunId, StringComparison.OrdinalIgnoreCase) Then Return
        If IsDisposed OrElse Not IsHandleCreated Then Return
        Try
            BeginInvoke(Sub() If Not IsDisposed Then AppendLiveLine(line))
        Catch
        End Try
    End Sub

    Private Sub OnExecutionProgressChanged(progress As LauncherRunProgress)
        If progress Is Nothing OrElse Not String.Equals(progress.RunId, _activeRunId, StringComparison.OrdinalIgnoreCase) Then Return
        If IsDisposed OrElse Not IsHandleCreated Then Return
        Try
            BeginInvoke(Sub()
                            If IsDisposed Then Return
                            lblElapsed.Text = TimeSpan.FromSeconds(Math.Max(0.0, progress.ElapsedSeconds)).ToString("mm\:ss", CultureInfo.InvariantCulture)
                            If progress.Percent.HasValue Then
                                prgRun.Style = ProgressBarStyle.Continuous
                                prgRun.Value = Math.Max(0, Math.Min(100, progress.Percent.Value))
                            Else
                                prgRun.Style = ProgressBarStyle.Marquee
                            End If
                        End Sub)
        Catch
        End Try
    End Sub

    Private Sub OnExecutionRunCompleted(result As LauncherRunResult)
    End Sub

    Private Sub AppendLiveLine(line As LauncherLogLine)
        If _liveLines.Count >= MaxLiveOutputLines Then _liveLines.RemoveAt(0)
        _liveLines.Add(line)
        rtbOutput.SelectionStart = rtbOutput.TextLength
        rtbOutput.SelectionLength = 0
        rtbOutput.SelectionColor = GetOutputLineColor(line.Severity, ThemeService.Palette)
        rtbOutput.AppendText(line.Text & Environment.NewLine)
        rtbOutput.ScrollToCaret()
    End Sub

    Private Sub ReplayLiveOutput()
        If rtbOutput Is Nothing OrElse rtbOutput.IsDisposed Then Return
        SendMessage(rtbOutput.Handle, WM_SETREDRAW, IntPtr.Zero, IntPtr.Zero)
        Try
            rtbOutput.Clear()
            Dim p = ThemeService.Palette
            For Each line In _liveLines
                rtbOutput.SelectionStart = rtbOutput.TextLength
                rtbOutput.SelectionLength = 0
                rtbOutput.SelectionColor = GetOutputLineColor(line.Severity, p)
                rtbOutput.AppendText(line.Text & Environment.NewLine)
            Next
        Finally
            SendMessage(rtbOutput.Handle, WM_SETREDRAW, New IntPtr(1), IntPtr.Zero)
            rtbOutput.Invalidate()
        End Try
    End Sub

    Private Sub UpdateDeckButtonVisibility()
        If btnRunInDeck IsNot Nothing Then btnRunInDeck.Visible = LauncherDeckHostRegistry.IsRegistered
    End Sub

    Private Sub UpdateActionButtons()
        Dim hasAction = (_selectedAction IsNot Nothing)
        Dim isPreset = (hasAction AndAlso _selectedAction.IsCustomPreset)
        btnRun.Enabled = (Not _isRunning AndAlso hasAction)
        btnRunInDeck.Enabled = (Not _isRunning AndAlso hasAction AndAlso LauncherDeckHostRegistry.IsRegistered)
        btnCancelRun.Enabled = _isRunning
        btnEditPreset.Enabled = isPreset
        btnDuplicatePreset.Enabled = isPreset
        btnDeletePreset.Enabled = isPreset
        Dim hasResult = (_lastResult IsNot Nothing AndAlso _lastResult.Record IsNot Nothing)
        Dim isFailure = (hasResult AndAlso (_lastResult.Verdict = LauncherRunVerdict.Failed OrElse _lastResult.Verdict = LauncherRunVerdict.TimedOut OrElse _lastResult.Verdict = LauncherRunVerdict.Cancelled))
        btnPostRerun.Enabled = (Not _isRunning AndAlso hasResult)
        btnPostCopyLog.Enabled = (_liveLines.Count > 0 OrElse (hasResult AndAlso Not String.IsNullOrEmpty(_lastResult.LogText)))
        btnPostOpenFolder.Enabled = (hasResult OrElse _currentRepoPath.Length > 0)
        btnPostDeliver.Enabled = (Not _isRunning AndAlso _isDeliverable)
        btnPostCreateBug.Enabled = isFailure
        btnPostAskAi.Enabled = isFailure
    End Sub

    ' ---- Post-run actions (Launcher tab) ----

    Private Sub OnPostRerunClick(sender As Object, e As EventArgs)
        If _lastResult IsNot Nothing AndAlso _lastResult.Record IsNot Nothing Then
            tabMain.SelectedTab = tabLauncher : Dim ignoreTask = RunActionAsync(RebuildActionFromRecord(_lastResult.Record), _lastResult.Record.RepoPath, preferDeck:=False)
        End If
    End Sub
    Private Sub OnPostCopyLogClick(sender As Object, e As EventArgs)
        Dim text = If(_lastResult IsNot Nothing AndAlso Not String.IsNullOrEmpty(_lastResult.LogText), _lastResult.LogText, rtbOutput.Text)
        If Not String.IsNullOrEmpty(text) Then Clipboard.SetText(text) : SetStatus("Copied run log to clipboard.", isError:=False)
    End Sub
    Private Sub OnPostOpenFolderClick(sender As Object, e As EventArgs)
        If Not LauncherPostRunService.OpenOutputFolder(LauncherPostRunService.ResolveOutputFolder(If(_lastResult IsNot Nothing, _lastResult.Record, Nothing), _selectedAction, _currentRepoPath)) Then SetStatus("No existing output or project folder was found.", isError:=True)
    End Sub
    Private Sub OnPostDeliverClick(sender As Object, e As EventArgs)
        Dim deliver = LauncherPostRunService.BuildDeliverToPhoneAction(_currentRepoKey, _currentRepoPath)
        If deliver Is Nothing Then SetStatus("This project is not configured for Deliver Build to Phone.", isError:=True) : Return
        Dim ignoreTask = RunActionAsync(deliver, _currentRepoPath, preferDeck:=False)
    End Sub
    Private Sub OnPostCreateBugClick(sender As Object, e As EventArgs)
        If _lastResult IsNot Nothing AndAlso _lastResult.Record IsNot Nothing AndAlso LauncherPostRunService.CreateBugTicketFromFailure(Me, _lastResult.Record, _lastResult.LogText, _portfolioRoot) Then SetStatus("Created bug ticket from failed run.", isError:=False)
    End Sub
    Private Sub OnPostAskAiClick(sender As Object, e As EventArgs)
        If _lastResult IsNot Nothing AndAlso _lastResult.Record IsNot Nothing Then LauncherPostRunService.AskAiSessionToFixFailure(Me, _lastResult.Record, _currentRepoPath, _lastResult.LogText, _portfolioRoot)
    End Sub

    ' ---- Recent Runs history ----

    Private Sub LoadHistory()
        Dim prev = GetSelectedHistoryRecord()
        Dim previousRunId = If(prev IsNot Nothing, prev.RunId, "")
        _historyRows.Clear()
        Try
            _historyRows.AddRange(LauncherHistoryStore.GetRecentRuns(If(chkHistoryAllProjects.Checked, "", _currentRepoKey), maxCount:=0, portfolioRoot:=_portfolioRoot))
        Catch
        End Try
        dgvHistory.Rows.Clear()
        Dim restoreIdx = -1
        For i = 0 To _historyRows.Count - 1
            Dim r = _historyRows(i)
            dgvHistory.Rows.Add(If(r.IsPinned, "📌", ""), r.RepoKey, r.ActionName, FormatStartedLocal(r.StartedAtUtc), $"{r.DurationSeconds.ToString("0.0", CultureInfo.InvariantCulture)} s", LauncherCategoryMetadata.GetVerdictDisplayName(r.Verdict), If(r.ExitCode.HasValue, r.ExitCode.Value.ToString(CultureInfo.InvariantCulture), "-"))
            If previousRunId.Length > 0 AndAlso String.Equals(r.RunId, previousRunId, StringComparison.OrdinalIgnoreCase) Then restoreIdx = i
        Next
        If restoreIdx >= 0 AndAlso restoreIdx < dgvHistory.Rows.Count Then
            dgvHistory.Rows(restoreIdx).Selected = True
        ElseIf dgvHistory.Rows.Count > 0 Then
            dgvHistory.Rows(0).Selected = True
        Else
            RenderHistoryLogPreview(Nothing)
        End If
        UpdateHistoryButtons()
    End Sub

    Private Function GetSelectedHistoryRecord() As LauncherRunRecord
        If dgvHistory Is Nothing OrElse dgvHistory.SelectedRows.Count = 0 Then Return Nothing
        Dim idx = dgvHistory.SelectedRows(0).Index
        Return If(idx >= 0 AndAlso idx < _historyRows.Count, _historyRows(idx), Nothing)
    End Function

    Private Sub OnHistorySelectionChanged(sender As Object, e As EventArgs)
        RenderHistoryLogPreview(GetSelectedHistoryRecord())
        UpdateHistoryButtons()
    End Sub

    Private Sub OnHistoryCellFormatting(sender As Object, e As DataGridViewCellFormattingEventArgs)
        If e.RowIndex < 0 OrElse e.RowIndex >= _historyRows.Count OrElse dgvHistory.Columns(e.ColumnIndex).Name <> "colHistVerdict" Then Return
        Dim colors = GetVerdictColors(_historyRows(e.RowIndex).Verdict, ThemeService.IsDark)
        e.CellStyle.ForeColor = colors.Fore
        e.CellStyle.BackColor = colors.Back
        e.CellStyle.SelectionForeColor = colors.Fore
        e.CellStyle.SelectionBackColor = colors.Back
    End Sub

    Private Sub RenderHistoryLogPreview(rec As LauncherRunRecord)
        If rtbHistoryLog Is Nothing OrElse rtbHistoryLog.IsDisposed Then Return
        If rec Is Nothing Then
            lblHistoryPreviewHeader.Text = "Select a run above to inspect its saved log."
            rtbHistoryLog.Clear()
            Return
        End If
        lblHistoryPreviewHeader.Text = $"{rec.RepoKey} / {rec.ActionName} - {LauncherCategoryMetadata.GetVerdictDisplayName(rec.Verdict)}" & If(rec.ExitCode.HasValue, $" (exit {rec.ExitCode.Value.ToString(CultureInfo.InvariantCulture)})", "")
        Dim logText = ""
        Try
            logText = LauncherHistoryStore.ReadLog(rec.RunId, _portfolioRoot)
        Catch
            logText = If(rec.LogTail, "")
        End Try
        SendMessage(rtbHistoryLog.Handle, WM_SETREDRAW, IntPtr.Zero, IntPtr.Zero)
        Try
            rtbHistoryLog.Clear()
            Dim p = ThemeService.Palette
            For Each rawLine In logText.Replace(vbCrLf, vbLf).Split(ControlChars.Lf)
                rtbHistoryLog.SelectionStart = rtbHistoryLog.TextLength
                rtbHistoryLog.SelectionLength = 0
                rtbHistoryLog.SelectionColor = GetOutputLineColor(LauncherExecutionService.ClassifyLine(rawLine), p)
                rtbHistoryLog.AppendText(rawLine & Environment.NewLine)
            Next
        Finally
            SendMessage(rtbHistoryLog.Handle, WM_SETREDRAW, New IntPtr(1), IntPtr.Zero)
            rtbHistoryLog.Invalidate()
        End Try
    End Sub

    Private Sub OnTogglePinClick(sender As Object, e As EventArgs)
        Dim rec = GetSelectedHistoryRecord()
        If rec Is Nothing Then Return
        Dim nextPin = Not rec.IsPinned
        If LauncherHistoryStore.SetPinned(rec.RunId, nextPin, _portfolioRoot) Then
            LoadHistory()
            SetStatus(If(nextPin, "Pinned run (kept across rotation).", "Unpinned run."), isError:=False)
        End If
    End Sub

    Private Sub OnHistRerunClick(sender As Object, e As EventArgs)
        Dim rec = GetSelectedHistoryRecord()
        If rec Is Nothing Then Return
        tabMain.SelectedTab = tabLauncher
        Dim ignoreTask = RunActionAsync(RebuildActionFromRecord(rec), rec.RepoPath, preferDeck:=False)
    End Sub

    Private Sub OnHistCopyLogClick(sender As Object, e As EventArgs)
        Dim rec = GetSelectedHistoryRecord()
        If rec Is Nothing Then Return
        Dim text = LauncherHistoryStore.ReadLog(rec.RunId, _portfolioRoot)
        If Not String.IsNullOrEmpty(text) Then
            Clipboard.SetText(text)
            SetStatus("Copied historical run log to clipboard.", isError:=False)
        End If
    End Sub

    Private Sub OnHistOpenFolderClick(sender As Object, e As EventArgs)
        Dim rec = GetSelectedHistoryRecord()
        If rec IsNot Nothing AndAlso Not LauncherPostRunService.OpenOutputFolder(LauncherPostRunService.ResolveOutputFolder(rec, Nothing, rec.RepoPath)) Then
            SetStatus("No existing output or project folder was found.", isError:=True)
        End If
    End Sub

    Private Sub OnHistDeliverClick(sender As Object, e As EventArgs)
        Dim rec = GetSelectedHistoryRecord()
        If rec Is Nothing Then Return
        Dim deliver = LauncherPostRunService.BuildDeliverToPhoneAction(rec.RepoKey, rec.RepoPath)
        If deliver Is Nothing Then
            SetStatus("This project is not configured for Deliver Build to Phone.", isError:=True)
            Return
        End If
        tabMain.SelectedTab = tabLauncher
        Dim ignoreTask = RunActionAsync(deliver, rec.RepoPath, preferDeck:=False)
    End Sub

    Private Sub OnHistCreateBugClick(sender As Object, e As EventArgs)
        Dim rec = GetSelectedHistoryRecord()
        If rec IsNot Nothing Then LauncherPostRunService.CreateBugTicketFromFailure(Me, rec, portfolioRoot:=_portfolioRoot)
    End Sub

    Private Sub OnHistAskAiClick(sender As Object, e As EventArgs)
        Dim rec = GetSelectedHistoryRecord()
        If rec IsNot Nothing Then LauncherPostRunService.AskAiSessionToFixFailure(Me, rec, rec.RepoPath, portfolioRoot:=_portfolioRoot)
    End Sub

    Private Sub UpdateHistoryButtons()
        Dim rec = GetSelectedHistoryRecord()
        Dim hasRec = (rec IsNot Nothing)
        Dim isFail = (hasRec AndAlso (rec.Verdict = LauncherRunVerdict.Failed OrElse rec.Verdict = LauncherRunVerdict.TimedOut OrElse rec.Verdict = LauncherRunVerdict.Cancelled))
        btnTogglePin.Enabled = hasRec
        btnHistRerun.Enabled = (Not _isRunning AndAlso hasRec)
        btnHistCopyLog.Enabled = hasRec
        btnHistOpenFolder.Enabled = hasRec
        btnHistDeliver.Enabled = (Not _isRunning AndAlso hasRec)
        btnHistCreateBug.Enabled = isFail
        btnHistAskAi.Enabled = isFail
    End Sub

    Private Shared Function RebuildActionFromRecord(rec As LauncherRunRecord) As LauncherAction
        Return New LauncherAction With {.Id = rec.ActionId, .RepoKey = rec.RepoKey, .Name = rec.ActionName, .Category = rec.Category, .CommandLine = rec.CommandLine, .WorkingDirectory = rec.WorkingDirectory, .ResourceNeed = rec.ResourceNeed, .TargetDevice = rec.TargetDevice, .Flavor = rec.Flavor, .OutputDirHint = rec.OutputDirHint, .PresetId = rec.PresetId, .IsCustomPreset = Not String.IsNullOrWhiteSpace(rec.PresetId)}
    End Function

    Private Shared Function FormatStartedLocal(isoUtc As String) As String
        Dim dto As DateTimeOffset
        If DateTimeOffset.TryParse(If(isoUtc, ""), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, dto) Then
            Return dto.ToLocalTime().ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)
        End If
        Return ""
    End Function

    Private Sub SetStatus(message As String, isError As Boolean)
        If lblStatus Is Nothing OrElse lblStatus.IsDisposed Then Return
        lblStatus.Text = If(message, "")
        lblStatus.ForeColor = If(isError, ThemeService.Palette.StatusDanger, ThemeService.Palette.TextMuted)
    End Sub

    ' ---- Modal sub-dialogs (DPI-safe, resizable, WorkingArea-clamped) ----

    ''' <summary>Modal DPI-safe editor to create or edit a custom saved preset in LauncherPresetStore.</summary>
    Public Shared Function PromptLauncherPreset(owner As IWin32Window, existing As LauncherPreset, repoKey As String, Optional isEdit As Boolean = False) As LauncherPreset
        Dim seed = If(existing IsNot Nothing, existing.Clone(), New LauncherPreset())
        Dim cleanRepo = If(repoKey, "").Trim()
        Using dlg As New Form()
            dlg.SuspendLayout()
            dlg.Text = If(isEdit, "Edit Custom Preset", "New Custom Preset")
            dlg.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
            dlg.AutoScaleMode = AutoScaleMode.Font
            dlg.ClientSize = New Size(560, 520)
            dlg.MinimumSize = New Size(460, 420)
            dlg.FormBorderStyle = FormBorderStyle.Sizable
            dlg.MaximizeBox = True
            dlg.MinimizeBox = True
            dlg.StartPosition = FormStartPosition.CenterParent
            dlg.Font = New Font("Segoe UI", 9.0F)

            Dim tbl As New TableLayoutPanel With {.Name = "tblPresetEditor", .Dock = DockStyle.Fill, .ColumnCount = 2, .RowCount = 13, .Padding = New Padding(14, 12, 14, 12)}
            tbl.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
            tbl.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
            For i = 0 To 10 : tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize)) : Next
            tbl.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))

            Dim txtName As New TextBox With {.Name = "txtName", .Dock = DockStyle.Fill, .Text = seed.Name, .PlaceholderText = "For example: Build Release Preview"}
            Dim pnlScope As New FlowLayoutPanel With {.Name = "pnlScope", .Dock = DockStyle.Fill, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .WrapContents = True}
            Dim rdoProject As New RadioButton With {.Name = "rdoProject", .Text = $"Project ({cleanRepo})", .AutoSize = True, .Enabled = (cleanRepo.Length > 0), .Checked = (seed.Scope = LauncherPresetScope.Project AndAlso cleanRepo.Length > 0)}
            Dim rdoGlobal As New RadioButton With {.Name = "rdoGlobal", .Text = "Global (all projects)", .AutoSize = True, .Checked = Not rdoProject.Checked}
            pnlScope.Controls.AddRange({rdoProject, rdoGlobal})

            Dim cmbCategory As New ComboBox With {.Name = "cmbCategory", .Dock = DockStyle.Fill, .DropDownStyle = ComboBoxStyle.DropDownList, .DisplayMember = "Value"}
            For Each cat In LauncherCategoryMetadata.GetOrderedCategories()
                cmbCategory.Items.Add(New KeyValuePair(Of LauncherCategory, String)(cat, LauncherCategoryMetadata.GetDisplayName(cat)))
                If cat = seed.Category Then cmbCategory.SelectedIndex = cmbCategory.Items.Count - 1
            Next
            If cmbCategory.SelectedIndex < 0 AndAlso cmbCategory.Items.Count > 0 Then cmbCategory.SelectedIndex = 0

            Dim txtCommand As New TextBox With {.Name = "txtCommand", .Dock = DockStyle.Fill, .Text = seed.Command, .PlaceholderText = "Command line to execute"}
            Dim txtArgs As New TextBox With {.Name = "txtArgs", .Dock = DockStyle.Fill, .Text = seed.Arguments, .PlaceholderText = "Optional flags or arguments.."}
            Dim txtDevice As New TextBox With {.Name = "txtDevice", .Dock = DockStyle.Fill, .Text = seed.TargetDevice, .PlaceholderText = "Optional device serial or stage name"}
            Dim txtFlavor As New TextBox With {.Name = "txtFlavor", .Dock = DockStyle.Fill, .Text = seed.Flavor, .PlaceholderText = "Optional build flavor"}
            Dim txtWorkDir As New TextBox With {.Name = "txtWorkDir", .Dock = DockStyle.Fill, .Text = seed.WorkingDirectory, .PlaceholderText = "Optional working folder (defaults to project root)"}

            Dim cmbResource As New ComboBox With {.Name = "cmbResource", .Dock = DockStyle.Fill, .DropDownStyle = ComboBoxStyle.DropDownList}
            For Each need As LauncherResourceNeed In [Enum].GetValues(GetType(LauncherResourceNeed))
                cmbResource.Items.Add(need)
                If need = seed.ResourceNeed Then cmbResource.SelectedIndex = cmbResource.Items.Count - 1
            Next
            Dim numTimeout As New NumericUpDown With {.Name = "numTimeout", .Minimum = 0, .Maximum = 14400, .Value = Math.Max(0, Math.Min(14400, seed.TimeoutSeconds)), .Width = 110}
            Dim txtOutputHint As New TextBox With {.Name = "txtOutputHint", .Dock = DockStyle.Fill, .Text = seed.OutputDirHint, .PlaceholderText = "Optional output folder hint"}

            Dim pnlFlags As New FlowLayoutPanel With {.Name = "pnlFlags", .Dock = DockStyle.Fill, .FlowDirection = FlowDirection.TopDown, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .WrapContents = False}
            Dim chkConfirm As New CheckBox With {.Name = "chkConfirm", .Text = "Require explicit confirmation before running", .AutoSize = True, .Checked = seed.RequireConfirmation}
            Dim txtConfirmWarn As New TextBox With {.Name = "txtConfirmWarn", .Width = 340, .Text = seed.ConfirmationWarning, .PlaceholderText = "Optional confirmation warning message"}
            Dim chkElevate As New CheckBox With {.Name = "chkElevate", .Text = "Run elevated (UAC prompt, output in elevated window)", .AutoSize = True, .Checked = seed.RequiresElevation}
            pnlFlags.Controls.AddRange({chkConfirm, txtConfirmWarn, chkElevate})

            Dim lblError As New Label With {.Name = "lblError", .AutoSize = True, .UseMnemonic = False, .Text = "", .ForeColor = ThemeService.Palette.StatusDanger}
            Dim pnlBtns As New FlowLayoutPanel With {.Name = "pnlButtons", .Dock = DockStyle.Fill, .FlowDirection = FlowDirection.RightToLeft, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .WrapContents = False}
            Dim btnSave As New Button With {.Name = "btnSave", .Text = "&Save", .AutoSize = True, .MinimumSize = New Size(86, 30), .Padding = New Padding(12, 0, 12, 0)}
            Dim btnDlgCancel As New Button With {.Name = "btnDlgCancel", .Text = "Cancel", .DialogResult = DialogResult.Cancel, .AutoSize = True, .MinimumSize = New Size(86, 30), .Padding = New Padding(12, 0, 12, 0), .Margin = New Padding(0, 0, 8, 0)}
            pnlBtns.Controls.AddRange({btnSave, btnDlgCancel})

            AddHandler btnSave.Click, Sub()
                                          If String.IsNullOrWhiteSpace(txtName.Text) Then lblError.Text = "Enter a preset name." : txtName.Focus() : Return
                                          If String.IsNullOrWhiteSpace(txtCommand.Text) Then lblError.Text = "Enter a command." : txtCommand.Focus() : Return
                                          Try
                                              LauncherCategoryMetadata.AssertNoCredentialTokens(txtCommand.Text, "command") : LauncherCategoryMetadata.AssertNoCredentialTokens(txtArgs.Text, "arguments")
                                              LauncherCategoryMetadata.AssertNoCredentialTokens(txtDevice.Text, "target device") : LauncherCategoryMetadata.AssertNoCredentialTokens(txtFlavor.Text, "flavor")
                                              LauncherCategoryMetadata.AssertNoCredentialTokens(txtWorkDir.Text, "working folder") : LauncherCategoryMetadata.AssertNoCredentialTokens(txtConfirmWarn.Text, "confirmation warning")
                                              LauncherCategoryMetadata.AssertNoCredentialTokens(txtOutputHint.Text, "output folder hint")
                                          Catch ex As Exception
                                              lblError.Text = ex.Message : Return
                                          End Try
                                          dlg.DialogResult = DialogResult.OK : dlg.Close()
                                      End Sub

            AddPresetRow(tbl, 0, "Name:", txtName) : AddPresetRow(tbl, 1, "Scope:", pnlScope)
            AddPresetRow(tbl, 2, "Category:", cmbCategory) : AddPresetRow(tbl, 3, "Command:", txtCommand)
            AddPresetRow(tbl, 4, "Arguments:", txtArgs) : AddPresetRow(tbl, 5, "Target:", txtDevice)
            AddPresetRow(tbl, 6, "Flavor:", txtFlavor) : AddPresetRow(tbl, 7, "Working folder:", txtWorkDir)
            AddPresetRow(tbl, 8, "Resource lock:", cmbResource) : AddPresetRow(tbl, 9, "Timeout (sec):", numTimeout)
            AddPresetRow(tbl, 10, "Output folder:", txtOutputHint)
            tbl.Controls.Add(pnlFlags, 1, 11) : tbl.Controls.Add(lblError, 0, 12) : tbl.Controls.Add(pnlBtns, 1, 12)
            dlg.Controls.Add(tbl) : dlg.AcceptButton = btnSave : dlg.CancelButton = btnDlgCancel
            dlg.ResumeLayout(False) : dlg.PerformLayout()
            UiState.ClampDialogToWorkingArea(dlg) : ThemeService.ApplyTheme(dlg)
            If dlg.ShowDialog(owner) <> DialogResult.OK Then Return Nothing

            Dim chosenCat = DirectCast(cmbCategory.SelectedItem, KeyValuePair(Of LauncherCategory, String)).Key
            Dim chosenNeed = DirectCast(cmbResource.SelectedItem, LauncherResourceNeed)
            Dim chosenScope = If(rdoProject.Checked, LauncherPresetScope.Project, LauncherPresetScope.[Global])
            Return New LauncherPreset With {.Id = If(isEdit, seed.Id, ""), .Name = txtName.Text.Trim(), .Description = seed.Description, .Scope = chosenScope, .ProjectKey = If(chosenScope = LauncherPresetScope.Project, cleanRepo, ""), .Category = chosenCat, .Command = txtCommand.Text.Trim(), .Arguments = If(txtArgs.Text, "").Trim(), .TargetDevice = If(txtDevice.Text, "").Trim(), .Flavor = If(txtFlavor.Text, "").Trim(), .WorkingDirectory = If(txtWorkDir.Text, "").Trim(), .ResourceNeed = chosenNeed, .TimeoutSeconds = CInt(numTimeout.Value), .OutputDirHint = If(txtOutputHint.Text, "").Trim(), .RequireConfirmation = chkConfirm.Checked, .ConfirmationWarning = If(txtConfirmWarn.Text, "").Trim(), .RequiresElevation = chkElevate.Checked, .CreatedAtUtc = seed.CreatedAtUtc}
        End Using
    End Function

    Private Shared Sub AddPresetRow(tbl As TableLayoutPanel, row As Integer, labelText As String, control As Control)
        Dim lbl As New Label With {.Text = labelText, .AutoSize = True, .Anchor = AnchorStyles.Left, .Margin = New Padding(0, 3, 10, 4)}
        control.Margin = New Padding(0, 0, 0, 5)
        tbl.Controls.Add(lbl, 0, row)
        tbl.Controls.Add(control, 1, row)
    End Sub

    Private Function ShowConflictDialog(conflict As LauncherConflictInfo) As (Resolution As LauncherConflictResolution, SelectedTarget As String)
        Dim hasAlt = (conflict.AlternativeTargets IsNot Nothing AndAlso conflict.AlternativeTargets.Count > 0)
        Dim chosenResolution = LauncherConflictResolution.Cancel
        Dim chosenTarget = ""
        Using dlg As New Form()
            dlg.SuspendLayout()
            dlg.Text = "Resource Busy"
            dlg.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
            dlg.AutoScaleMode = AutoScaleMode.Font
            dlg.ClientSize = New Size(520, 260)
            dlg.MinimumSize = New Size(420, 220)
            dlg.FormBorderStyle = FormBorderStyle.Sizable
            dlg.MaximizeBox = True
            dlg.MinimizeBox = True
            dlg.StartPosition = FormStartPosition.CenterParent
            dlg.Font = New Font("Segoe UI", 9.0F)

            Dim tbl As New TableLayoutPanel With {.Name = "tblConflict", .Dock = DockStyle.Fill, .ColumnCount = 1, .RowCount = 4, .Padding = New Padding(14, 12, 14, 12)}
            tbl.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))

            Dim lblMsg As New Label With {.Name = "lblConflictMsg", .AutoSize = True, .Dock = DockStyle.Fill, .UseMnemonic = False, .Text = conflict.Message}
            Dim holderText = If(String.IsNullOrWhiteSpace(conflict.HolderSummary), $"Active: {conflict.ActiveCount}/{conflict.CapacityLimit}", $"Active: {conflict.ActiveCount}/{conflict.CapacityLimit} - {conflict.HolderSummary}")
            Dim lblHolders As New Label With {.Name = "lblConflictHolders", .AutoSize = True, .Dock = DockStyle.Fill, .UseMnemonic = False, .Padding = New Padding(0, 6, 0, 8), .Text = holderText}
            Dim pnlAlt As New FlowLayoutPanel With {.Name = "pnlAltTarget", .Dock = DockStyle.Fill, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .Visible = hasAlt}
            Dim cmbAlt As New ComboBox With {.Name = "cmbAltTarget", .DropDownStyle = ComboBoxStyle.DropDownList, .Width = 220}
            If hasAlt Then
                For Each t In conflict.AlternativeTargets : cmbAlt.Items.Add(t) : Next
                cmbAlt.SelectedIndex = 0
            End If
            pnlAlt.Controls.AddRange({New Label With {.Text = "Free alternative target:", .AutoSize = True, .Margin = New Padding(0, 5, 6, 0)}, cmbAlt})

            Dim pnlBtns As New FlowLayoutPanel With {.Name = "pnlButtons", .Dock = DockStyle.Fill, .FlowDirection = FlowDirection.RightToLeft, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .WrapContents = True}
            Dim btnDlgCancel As New Button With {.Name = "btnDlgCancel", .Text = "Cancel", .DialogResult = DialogResult.Cancel, .AutoSize = True, .MinimumSize = New Size(86, 30), .Padding = New Padding(10, 0, 10, 0)}
            Dim btnWait As New Button With {.Name = "btnWait", .Text = "&Wait Automatically", .AutoSize = True, .MinimumSize = New Size(130, 30), .Padding = New Padding(10, 0, 10, 0), .Margin = New Padding(0, 0, 8, 0)}
            Dim btnPick As New Button With {.Name = "btnPick", .Text = "&Pick Free Alternative Target", .AutoSize = True, .MinimumSize = New Size(170, 30), .Padding = New Padding(10, 0, 10, 0), .Margin = New Padding(0, 0, 8, 0), .Visible = hasAlt}
            AddHandler btnWait.Click, Sub()
                                          chosenResolution = LauncherConflictResolution.WaitAutomatically
                                          dlg.DialogResult = DialogResult.OK
                                          dlg.Close()
                                      End Sub
            AddHandler btnPick.Click, Sub()
                                          chosenResolution = LauncherConflictResolution.PickAlternativeTarget
                                          chosenTarget = If(cmbAlt.SelectedItem IsNot Nothing, cmbAlt.SelectedItem.ToString(), "")
                                          dlg.DialogResult = DialogResult.OK
                                          dlg.Close()
                                      End Sub
            pnlBtns.Controls.AddRange({btnDlgCancel, btnWait, btnPick})
            tbl.Controls.Add(lblMsg, 0, 0) : tbl.Controls.Add(lblHolders, 0, 1) : tbl.Controls.Add(pnlAlt, 0, 2) : tbl.Controls.Add(pnlBtns, 0, 3)
            dlg.Controls.Add(tbl) : dlg.CancelButton = btnDlgCancel
            dlg.ResumeLayout(False) : dlg.PerformLayout()
            UiState.ClampDialogToWorkingArea(dlg) : ThemeService.ApplyTheme(dlg)
            If dlg.ShowDialog(Me) <> DialogResult.OK Then Return (LauncherConflictResolution.Cancel, "")
        End Using
        Return (chosenResolution, chosenTarget)
    End Function

    Private Function ShowConfirmationCard(action As LauncherAction, assessment As LauncherSafetyAssessment) As Boolean
        Using dlg As New Form()
            dlg.SuspendLayout()
            dlg.Text = If(String.IsNullOrWhiteSpace(assessment.ConfirmationTitle), "Confirm Action", assessment.ConfirmationTitle)
            dlg.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
            dlg.AutoScaleMode = AutoScaleMode.Font
            dlg.ClientSize = New Size(560, 270)
            dlg.MinimumSize = New Size(440, 220)
            dlg.FormBorderStyle = FormBorderStyle.Sizable
            dlg.MaximizeBox = True
            dlg.MinimizeBox = True
            dlg.StartPosition = FormStartPosition.CenterParent
            dlg.Font = New Font("Segoe UI", 9.0F)

            Dim tbl As New TableLayoutPanel With {.Name = "tblConfirm", .Dock = DockStyle.Fill, .ColumnCount = 1, .RowCount = 4, .Padding = New Padding(14, 12, 14, 12)}
            tbl.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))
            tbl.RowStyles.Add(New RowStyle(SizeType.Percent, 100.0F))
            tbl.RowStyles.Add(New RowStyle(SizeType.AutoSize))

            Dim warnColors = GetVerdictColors(LauncherRunVerdict.Failed, ThemeService.IsDark)
            Dim pnlWarn As New Panel With {.Name = "pnlConfirmWarn", .Dock = DockStyle.Fill, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .Padding = New Padding(10, 8, 10, 8), .BackColor = warnColors.Back}
            Dim lblWarn As New Label With {.Name = "lblConfirmWarn", .AutoSize = True, .Dock = DockStyle.Fill, .UseMnemonic = False, .Font = _boldFont, .ForeColor = warnColors.Fore, .Text = assessment.Reason}
            pnlWarn.Controls.Add(lblWarn)
            Dim lblAct As New Label With {.Name = "lblConfirmAction", .AutoSize = True, .Dock = DockStyle.Fill, .UseMnemonic = False, .Padding = New Padding(0, 8, 0, 4), .Text = $"Action: {action.Name}  (force flags cannot skip this check)"}
            Dim txtCmd As New TextBox With {.Name = "txtConfirmCommand", .Dock = DockStyle.Fill, .Multiline = True, .ReadOnly = True, .ScrollBars = ScrollBars.Vertical, .Font = _monoFont, .Text = action.CommandLine}

            Dim pnlBtns As New FlowLayoutPanel With {.Name = "pnlButtons", .Dock = DockStyle.Fill, .FlowDirection = FlowDirection.RightToLeft, .AutoSize = True, .AutoSizeMode = AutoSizeMode.GrowAndShrink, .WrapContents = False, .Padding = New Padding(0, 8, 0, 0)}
            Dim btnDlgCancel As New Button With {.Name = "btnDlgCancel", .Text = "Cancel", .DialogResult = DialogResult.Cancel, .AutoSize = True, .MinimumSize = New Size(96, 30), .Padding = New Padding(12, 0, 12, 0)}
            Dim btnProceed As New Button With {.Name = "btnConfirmRun", .Text = "Run Anyway", .DialogResult = DialogResult.OK, .AutoSize = True, .MinimumSize = New Size(110, 30), .Padding = New Padding(12, 0, 12, 0), .Margin = New Padding(0, 0, 8, 0)}
            pnlBtns.Controls.AddRange({btnDlgCancel, btnProceed})

            tbl.Controls.Add(pnlWarn, 0, 0) : tbl.Controls.Add(lblAct, 0, 1) : tbl.Controls.Add(txtCmd, 0, 2) : tbl.Controls.Add(pnlBtns, 0, 3)
            dlg.Controls.Add(tbl) : dlg.CancelButton = btnDlgCancel : dlg.AcceptButton = Nothing
            AddHandler dlg.Shown, Sub() btnDlgCancel.Focus()
            dlg.ResumeLayout(False) : dlg.PerformLayout()
            UiState.ClampDialogToWorkingArea(dlg) : ThemeService.ApplyTheme(dlg)
            pnlWarn.BackColor = warnColors.Back : lblWarn.ForeColor = warnColors.Fore
            Return dlg.ShowDialog(Me) = DialogResult.OK
        End Using
    End Function
End Class
