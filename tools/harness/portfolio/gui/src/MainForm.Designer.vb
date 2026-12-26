Option Explicit On
Option Strict On

Partial Class MainForm
    Inherits Form

    Private components As System.ComponentModel.IContainer = Nothing

    Friend pnlTopActions As FlowLayoutPanel
    Friend btnStartLoop As Button
    Friend btnStartOne As Button
    Friend btnStartDrain As Button
    Friend btnStop As Button
    Friend btnKill As Button
    Friend btnPause As Button
    Friend btnResume As Button
    Friend btnReport As Button
    Friend btnCharts As Button
    Friend btnStats As Button
    Friend btnProblems As Button
    Friend btnAnswer As Button
    Friend btnNewSpec As Button
    Friend btnDictateTask As Button
    Friend btnVoiceSettings As Button
    Friend btnDoctor As Button
    Friend btnGuide As Button
    Friend btnRegister As Button
    Friend btnProviders As Button
    Friend btnLimits As Button
    Friend btnSessions As Button
    Friend btnLauncher As Button
    Friend btnWorkspaces As Button
    Friend btnPalette As Button
    Friend btnAbout As Button
    Friend btnStartMore As Button
    Friend btnMore As Button
    Friend btnQueueMenu As Button

    Friend pnlBanner As Panel
    Friend lblStatus As Label
    Friend lblNextCandidate As Label
    Friend lblHealthBadge As Label
    Friend btnTheme As Button

    Friend splitMain As SplitContainer
    Friend btnOpenQueue As Button
    Friend btnDryRun As Button
    Friend btnArrange As Button
    Friend btnUp As Button
    Friend btnDown As Button
    Friend pnlSteer As FlowLayoutPanel
    Friend txtSteer As TextBox
    Friend btnPin As Button
    Friend btnRunNow As Button
    Friend btnHold As Button
    Friend btnRelease As Button
    Friend pnlPinNotice As TableLayoutPanel
    Friend lblPinNotice As Label
    Friend btnDismissPinNotice As Button
    Friend dgvRepos As DataGridView
    Friend tabLeft As TabControl
    Friend tabProjects As TabPage
    Friend tabQueue As TabPage
    Friend pnlTabHeaderProjects As Panel
    Friend btnPopoutProjects As Button
    Friend pnlTabHeaderQueue As Panel
    Friend btnPopoutQueue As Button
    Friend dgvQueue As DataGridView

    Friend splitRightMonitor As SplitContainer
    Friend pnlWorkersHeader As Panel
    Friend lblWorkers As Label
    Friend btnStopWorker As Button
    Friend pnlWorkersHeaderGap As Panel
    Friend btnPopoutWorkers As Button
    Friend dgvWorkers As DataGridView
    Friend pnlPassesHeader As Panel
    Friend lblPasses As Label
    Friend btnPopoutPasses As Button
    Friend dgvPasses As DataGridView

    Friend pnlBottom As Panel
    Friend splBottom As Splitter
    Friend pnlBottomBar As Panel
    Friend pnlBottomControls As FlowLayoutPanel
    Friend pnlDaemonHealth As Panel
    Friend lblDaemonHealth As Label
    Friend btnToggleConsole As Button
    Friend chkAutoRefresh As CheckBox
    Friend btnRefreshNow As Button
    Friend btnClearConsole As Button
    Friend btnCopyConsole As Button
    Friend chkKeepDaemonAlive As CheckBox
    Friend lblPqPath As Label
    Friend txtConsole As TextBox
    Friend tipMain As ToolTip

    Protected Overrides Sub Dispose(disposing As Boolean)
        Try
            If disposing AndAlso (components IsNot Nothing) Then
                components.Dispose()
            End If
        Finally
            MyBase.Dispose(disposing)
        End Try
    End Sub

    Private Sub InitializeComponent()
        Me.components = New System.ComponentModel.Container()
        Me.tipMain = New ToolTip(Me.components)

        Me.pnlTopActions = New FlowLayoutPanel()
        Me.btnStartLoop = New Button()
        Me.btnStartOne = New Button()
        Me.btnStartDrain = New Button()
        Me.btnStop = New Button()
        Me.btnKill = New Button()
        Me.btnPause = New Button()
        Me.btnResume = New Button()
        Me.btnReport = New Button()
        Me.btnCharts = New Button()
        Me.btnStats = New Button()
        Me.btnProblems = New Button()
        Me.btnAnswer = New Button()
        Me.btnNewSpec = New Button()
        Me.btnDictateTask = New Button()
        Me.btnVoiceSettings = New Button()
        Me.btnDoctor = New Button()
        Me.btnGuide = New Button()
        Me.btnRegister = New Button()
        Me.btnProviders = New Button()
        Me.btnLimits = New Button()
        Me.btnSessions = New Button()
        Me.btnLauncher = New Button()
        Me.btnWorkspaces = New Button()
        Me.btnPalette = New Button()
        Me.btnAbout = New Button()
        Me.btnStartMore = New Button()
        Me.btnMore = New Button()
        Me.btnQueueMenu = New Button()

        Me.pnlBanner = New Panel()
        Me.lblStatus = New Label()
        Me.lblHealthBadge = New Label()
        Me.btnTheme = New Button()
        Me.lblNextCandidate = New Label()

        Me.splitMain = New SplitContainer()
        Me.btnOpenQueue = New Button()
        Me.btnDryRun = New Button()
        Me.btnArrange = New Button()
        Me.btnUp = New Button()
        Me.btnDown = New Button()
        Me.pnlSteer = New FlowLayoutPanel()
        Me.txtSteer = New TextBox()
        Me.btnPin = New Button()
        Me.btnRunNow = New Button()
        Me.btnHold = New Button()
        Me.btnRelease = New Button()
        Me.pnlPinNotice = New TableLayoutPanel()
        Me.lblPinNotice = New Label()
        Me.btnDismissPinNotice = New Button()
        Me.dgvRepos = New DataGridView()
        Me.tabLeft = New TabControl()
        Me.tabProjects = New TabPage()
        Me.tabQueue = New TabPage()
        Me.pnlTabHeaderProjects = New Panel()
        Me.btnPopoutProjects = New Button()
        Me.pnlTabHeaderQueue = New Panel()
        Me.btnPopoutQueue = New Button()
        Me.dgvQueue = New DataGridView()

        Me.splitRightMonitor = New SplitContainer()
        Me.pnlWorkersHeader = New Panel()
        Me.lblWorkers = New Label()
        Me.btnStopWorker = New Button()
        Me.pnlWorkersHeaderGap = New Panel()
        Me.btnPopoutWorkers = New Button()
        Me.dgvWorkers = New DataGridView()
        Me.pnlPassesHeader = New Panel()
        Me.lblPasses = New Label()
        Me.btnPopoutPasses = New Button()
        Me.dgvPasses = New DataGridView()

        Me.pnlBottom = New Panel()
        Me.splBottom = New Splitter()
        Me.pnlBottomBar = New Panel()
        Me.pnlBottomControls = New FlowLayoutPanel()
        Me.pnlDaemonHealth = New Panel()
        Me.lblDaemonHealth = New Label()
        Me.btnToggleConsole = New Button()
        Me.chkAutoRefresh = New CheckBox()
        Me.btnRefreshNow = New Button()
        Me.btnClearConsole = New Button()
        Me.btnCopyConsole = New Button()
        Me.chkKeepDaemonAlive = New CheckBox()
        Me.lblPqPath = New Label()
        Me.txtConsole = New TextBox()

        CType(Me.splitMain, System.ComponentModel.ISupportInitialize).BeginInit()
        Me.splitMain.Panel1.SuspendLayout()
        Me.splitMain.Panel2.SuspendLayout()
        Me.splitMain.SuspendLayout()

        CType(Me.splitRightMonitor, System.ComponentModel.ISupportInitialize).BeginInit()
        Me.splitRightMonitor.Panel1.SuspendLayout()
        Me.splitRightMonitor.Panel2.SuspendLayout()
        Me.splitRightMonitor.SuspendLayout()

        CType(Me.dgvRepos, System.ComponentModel.ISupportInitialize).BeginInit()
        CType(Me.dgvQueue, System.ComponentModel.ISupportInitialize).BeginInit()
        CType(Me.dgvWorkers, System.ComponentModel.ISupportInitialize).BeginInit()
        CType(Me.dgvPasses, System.ComponentModel.ISupportInitialize).BeginInit()
        Me.SuspendLayout()

        ' --- pnlTopActions ---
        Me.pnlTopActions.Dock = DockStyle.Top
        Me.pnlTopActions.AutoSize = True
        Me.pnlTopActions.AutoSizeMode = AutoSizeMode.GrowAndShrink
        Me.pnlTopActions.WrapContents = True
        Me.pnlTopActions.Padding = New Padding(8, 6, 8, 6)

        ' Primary Action per BUTTONS Contract
        Me.btnStartLoop.Name = "btnStartLoop"
        Me.btnStartLoop.Text = "▶ &Start Worker"
        Me.btnStartLoop.Size = New Size(170, 36)
        Me.btnStartLoop.Font = New Font("Segoe UI", 9.0F, FontStyle.Bold)
        Me.btnStartLoop.AccessibleName = "Start Continuous Worker Loop"
        Me.btnStartLoop.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnStartLoop, "Launches continuous runner worker in an independent PowerShell terminal ('pq start')")

        Me.btnStartOne.Name = "btnStartOne"
        Me.btnStartOne.Text = "▶ Start &1 Pass"
        Me.btnStartOne.Size = New Size(125, 36)
        Me.btnStartOne.AccessibleName = "Start Single Pass Worker"
        Me.btnStartOne.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnStartOne, "Runs one ticket pass and terminates ('pq start -MaxTickets 1')")

        Me.btnStartDrain.Name = "btnStartDrain"
        Me.btnStartDrain.Text = "▶ Start &Drain"
        Me.btnStartDrain.Size = New Size(115, 36)
        Me.btnStartDrain.AccessibleName = "Start Drain Mode"
        Me.btnStartDrain.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnStartDrain, "Processes all currently dispatchable tickets until queue is empty ('pq start -Drain')")

        ' Warning Action
        Me.btnStop.Name = "btnStop"
        Me.btnStop.Text = "⏹ S&top Workers"
        Me.btnStop.Size = New Size(130, 36)
        Me.btnStop.Font = New Font("Segoe UI", 9.0F, FontStyle.Bold)
        Me.btnStop.AccessibleName = "Gracefully Stop Workers"
        Me.btnStop.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnStop, "Signals active workers to finish their current ticket and exit gracefully ('pq stop')")

        ' Destructive Action
        Me.btnKill.Name = "btnKill"
        Me.btnKill.Text = "✖ Force &Kill"
        Me.btnKill.Size = New Size(115, 36)
        Me.btnKill.Font = New Font("Segoe UI", 9.0F, FontStyle.Bold)
        Me.btnKill.AccessibleName = "Force Kill Worker Trees"
        Me.btnKill.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnKill, "Emergency stop: forcefully terminates worker process trees mid-pass ('pq stop -Kill')")

        ' Owner controls and read-only views: each runs at once, also while another command is running
        Me.btnPause.Name = "btnPause"
        Me.btnPause.Text = "⏸ Pause"
        Me.btnPause.Size = New Size(85, 36)
        Me.btnPause.AccessibleName = "Pause Workers"
        Me.btnPause.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnPause, "No worker launches a new pass; passes in flight finish ('pq pause')")

        Me.btnResume.Name = "btnResume"
        Me.btnResume.Text = "⏯ Resume"
        Me.btnResume.Size = New Size(95, 36)
        Me.btnResume.AccessibleName = "Resume Workers"
        Me.btnResume.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnResume, "Workers launch new passes again ('pq resume')")

        Me.btnReport.Name = "btnReport"
        Me.btnReport.Text = "📊 Report"
        Me.btnReport.Size = New Size(90, 36)
        Me.btnReport.AccessibleName = "Report of the last day"
        Me.btnReport.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnReport, "Opens the daily activity report window (passes, outcomes, cost estimate, and findings)")

        Me.btnCharts.Name = "btnCharts"
        Me.btnCharts.Text = "📈 &Charts"
        Me.btnCharts.Size = New Size(95, 36)
        Me.btnCharts.AccessibleName = "Usage and Success Charts"
        Me.btnCharts.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnCharts, "Updates and opens the interactive HTML charts of providers, models, projects, daily timeline, and status-change success ('pq charts') (Ctrl+G)")

        Me.btnStats.Name = "btnStats"
        Me.btnStats.Text = "📐 St&ats"
        Me.btnStats.Size = New Size(95, 36)
        Me.btnStats.AccessibleName = "Project Statistics"
        Me.btnStats.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnStats, "Collects today's statistics of every registered project and opens the HTML page ('pq project-stats') (Ctrl+T)")

        Me.btnProblems.Name = "btnProblems"
        Me.btnProblems.Text = "⚠ Problems"
        Me.btnProblems.Size = New Size(100, 36)
        Me.btnProblems.AccessibleName = "Open findings"
        Me.btnProblems.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnProblems, "Opens the open problems window with plain-language explanations and next steps")

        Me.btnAnswer.Name = "btnAnswer"
        Me.btnAnswer.Text = "❓ Answer questions"
        Me.btnAnswer.AutoSize = True
        Me.btnAnswer.MinimumSize = New Size(140, 36)
        Me.btnAnswer.AccessibleName = "Answer questions"
        Me.btnAnswer.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnAnswer, "Opens a terminal in the canon checkout running claude ""/sza:spec-quiz --all"" - one sitting over the waiting questions of every project")

        ' Parameterized command with ellipsis per BUTTONS
        Me.btnNewSpec.Name = "btnNewSpec"
        Me.btnNewSpec.Text = "📝 &New Spec.."
        Me.btnNewSpec.Size = New Size(130, 36)
        Me.btnNewSpec.Font = New Font("Segoe UI", 9.0F, FontStyle.Bold)
        Me.btnNewSpec.AccessibleName = "New Ticket Specification"
        Me.btnNewSpec.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnNewSpec, "Opens specification capture dialog to draft a new ticket via spec-draft.ps1 (Ctrl+N)")

        Me.btnDictateTask.Name = "btnDictateTask"
        Me.btnDictateTask.Text = "Dic&tate Task"
        Me.btnDictateTask.Size = New Size(135, 36)
        Me.btnDictateTask.AccessibleName = "Dictate Voice Task"
        Me.btnDictateTask.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnDictateTask, "Dictate a new task by voice with review card and attached audio (Ctrl+Shift+V)")

        Me.btnVoiceSettings.Name = "btnVoiceSettings"
        Me.btnVoiceSettings.Text = "&Voice Settings.."
        Me.btnVoiceSettings.Size = New Size(140, 36)
        Me.btnVoiceSettings.AccessibleName = "Voice Dictation Settings"
        Me.btnVoiceSettings.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnVoiceSettings, "Configure voice language, local offline speech CLI/model, audio attachment, and dictation hotkey")

        Me.btnDoctor.Name = "btnDoctor"
        Me.btnDoctor.Text = "🩺 Doc&tor"
        Me.btnDoctor.Size = New Size(100, 36)
        Me.btnDoctor.AccessibleName = "Run Diagnostic Doctor"
        Me.btnDoctor.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnDoctor, "Performs health and stamp checks across all registered repositories (Ctrl+D)")

        Me.btnGuide.Name = "btnGuide"
        Me.btnGuide.Text = "📖 &Guide"
        Me.btnGuide.Size = New Size(105, 36)
        Me.btnGuide.AccessibleName = "Open Operator Guide"
        Me.btnGuide.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnGuide, "Opens the operator guide (opens in your Markdown viewer, or as a web page in your browser if none is installed) (F1)")

        ' Parameterized command with ellipsis
        Me.btnRegister.Name = "btnRegister"
        Me.btnRegister.Text = "➕ &Register.."
        Me.btnRegister.Size = New Size(120, 36)
        Me.btnRegister.AccessibleName = "Register Repository"
        Me.btnRegister.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnRegister, "Registers a repository into the portfolio registry repos.json ('pq register') (Ctrl+R)")

        ' Parameterized command with ellipsis: which model providers spend tokens, and in what order
        Me.btnProviders.Name = "btnProviders"
        Me.btnProviders.Text = "🔀 Pro&viders.."
        Me.btnProviders.Size = New Size(125, 36)
        Me.btnProviders.AccessibleName = "Model Providers"
        Me.btnProviders.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnProviders, "Chooses which model providers (OpenAI, Anthropic, Gemini, z.ai) spend tokens and in what order ('pq agents')")

        ' Modeless overview window: subscription plans, quota pools, active holds, reset countdowns
        Me.btnLimits.Name = "btnLimits"
        Me.btnLimits.Text = "💳 &Limits"
        Me.btnLimits.Size = New Size(95, 36)
        Me.btnLimits.AccessibleName = "Subscriptions and Limits"
        Me.btnLimits.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnLimits, "Opens a separate window showing subscriptions, quotas, active holds, and reset times for all providers (Ctrl+L)")

        ' Modeless Active & Recent Sessions window: live tracking, focus, pop-out, and one-click resume
        Me.btnSessions.Name = "btnSessions"
        Me.btnSessions.Text = "💬 S&essions"
        Me.btnSessions.Size = New Size(105, 36)
        Me.btnSessions.AccessibleName = "Active and Recent Sessions"
        Me.btnSessions.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnSessions, "Opens the Active & Recent Sessions window to monitor, focus, pop out, or resume sessions (Ctrl+Shift+S)")

        ' Modeless Build & Run Launcher window: auto-discovered checks, builds, tests, app launches, and presets
        Me.btnLauncher.Name = "btnLauncher"
        Me.btnLauncher.Text = "🚀 Launcher"
        Me.btnLauncher.Size = New Size(105, 36)
        Me.btnLauncher.AccessibleName = "Build and Run Launcher"
        Me.btnLauncher.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnLauncher, "Opens the Build & Run Launcher window for project builds, checks, tests, and presets (Ctrl+Shift+B)")

        Me.btnAbout.Name = "btnAbout"
        Me.btnAbout.Text = "ℹ A&bout"
        Me.btnAbout.Size = New Size(90, 36)
        Me.btnAbout.AccessibleName = "About PQ Control Panel"
        Me.btnAbout.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnAbout, "What this panel is, its version, its author and its documentation")

        ' Menu buttons. The commands they list stay Button objects (text, tooltip, state, handler) outside the bar:
        ' btnStartOne, btnStartDrain, btnRegister, btnDoctor, btnGuide, btnAbout, btnArrange, btnDryRun, btnOpenQueue.
        Me.btnStartMore.Name = "btnStartMore"
        Me.btnStartMore.Text = "▾"
        Me.btnStartMore.AccessibleName = "More ways to start a worker"
        Me.btnStartMore.AccessibleRole = AccessibleRole.ButtonMenu
        Me.tipMain.SetToolTip(Me.btnStartMore, "One pass, or drain the queue")

        Me.btnWorkspaces.Name = "btnWorkspaces"
        Me.btnWorkspaces.Text = "🗂 &Workspaces ▾"
        Me.btnWorkspaces.AccessibleName = "Workspace presets menu"
        Me.btnWorkspaces.AccessibleRole = AccessibleRole.ButtonMenu
        Me.tipMain.SetToolTip(Me.btnWorkspaces, "Save, restore, rename, or delete named multi-monitor workspace presets")

        Me.btnPalette.Name = "btnPalette"
        Me.btnPalette.Text = "🔎 Palette (Ctrl+K)"
        Me.btnPalette.Size = New Size(135, 36)
        Me.btnPalette.AccessibleName = "Command Palette (Ctrl+K)"
        Me.btnPalette.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnPalette, "Opens the Portfolio Command Palette (Ctrl+K or Ctrl+Shift+P)")

        Me.btnMore.Name = "btnMore"
        Me.btnMore.Text = "&More ▾"
        Me.btnMore.AccessibleName = "More commands"
        Me.btnMore.AccessibleRole = AccessibleRole.ButtonMenu
        Me.tipMain.SetToolTip(Me.btnMore, "Register a repository, Voice Settings, Doctor, Guide, About, Global Palette Hotkey")

        Me.pnlTopActions.Controls.AddRange({Me.btnStartLoop, Me.btnStartMore, Me.btnStop, Me.btnKill, Me.btnPause, Me.btnResume, Me.btnAnswer, Me.btnNewSpec, Me.btnDictateTask, Me.btnProblems, Me.btnReport, Me.btnCharts, Me.btnStats, Me.btnProviders, Me.btnLimits, Me.btnSessions, Me.btnLauncher, Me.btnWorkspaces, Me.btnPalette, Me.btnMore})

        ' One row of equal-height buttons, each as wide as its caption; a wider left margin separates the groups.
        For Each barButton In Me.pnlTopActions.Controls.OfType(Of Button)()
            barButton.AutoSize = True
            barButton.AutoSizeMode = AutoSizeMode.GrowAndShrink
            barButton.MinimumSize = New Size(0, 32)
            barButton.MaximumSize = New Size(0, 32)
            barButton.Padding = New Padding(3, 0, 3, 0)
            barButton.Margin = New Padding(0, 2, 4, 2)
        Next
        Me.btnStartLoop.Margin = New Padding(0, 2, 0, 2)
        For Each groupStart In {Me.btnStop, Me.btnAnswer, Me.btnProblems}
            groupStart.Margin = New Padding(12, 2, 4, 2)
        Next
        Me.btnResume.Visible = False

        ' --- pnlBanner ---
        Me.pnlBanner.Name = "pnlBanner"
        Me.pnlBanner.Dock = DockStyle.Top
        Me.pnlBanner.Height = 38
        Me.pnlBanner.Padding = New Padding(12, 0, 12, 0)

        Me.lblStatus.Name = "lblStatus"
        Me.lblStatus.Dock = DockStyle.Left
        Me.lblStatus.AutoSize = False
        Me.lblStatus.Width = 430
        Me.lblStatus.AutoEllipsis = True
        Me.lblStatus.TextAlign = ContentAlignment.MiddleLeft
        Me.lblStatus.Font = New Font("Segoe UI", 9.75F, FontStyle.Bold)
        Me.lblStatus.ForeColor = Color.White
        Me.lblStatus.Text = "⚪ READY - no workers running"

        Me.btnTheme.Name = "btnTheme"
        Me.btnTheme.Dock = DockStyle.Right
        Me.btnTheme.AutoSize = True
        Me.btnTheme.AutoSizeMode = AutoSizeMode.GrowAndShrink
        Me.btnTheme.MinimumSize = New Size(136, 0)
        Me.btnTheme.Width = 148
        Me.btnTheme.Padding = New Padding(8, 0, 8, 0)
        Me.btnTheme.Text = "Theme: System"
        Me.btnTheme.FlatStyle = FlatStyle.Flat
        Me.btnTheme.FlatAppearance.BorderSize = 1
        Me.btnTheme.BackColor = Color.Transparent
        Me.btnTheme.ForeColor = Color.FromArgb(225, 238, 255)
        Me.btnTheme.Font = New Font("Segoe UI", 8.5F)
        Me.btnTheme.AccessibleName = "Toggle Theme"
        Me.tipMain.SetToolTip(Me.btnTheme, "Toggles between System, Dark, and Light themes per APP-STYLE")

        Me.lblNextCandidate.Name = "lblNextCandidate"
        Me.lblNextCandidate.Dock = DockStyle.Fill
        Me.lblNextCandidate.Padding = New Padding(0, 0, 10, 0)
        Me.lblNextCandidate.TextAlign = ContentAlignment.MiddleRight
        Me.lblNextCandidate.Font = New Font("Segoe UI", 9.0F)
        Me.lblNextCandidate.ForeColor = Color.FromArgb(200, 225, 255)
        Me.lblNextCandidate.Text = "Next: loading.."

        Me.lblHealthBadge.Name = "lblHealthBadge"
        Me.lblHealthBadge.Dock = DockStyle.Right
        Me.lblHealthBadge.AutoSize = False
        Me.lblHealthBadge.MinimumSize = New Size(106, 0)
        Me.lblHealthBadge.Width = 106
        Me.lblHealthBadge.Padding = New Padding(8, 0, 8, 0)
        Me.lblHealthBadge.TextAlign = ContentAlignment.MiddleCenter
        Me.lblHealthBadge.Font = New Font("Segoe UI", 8.5F, FontStyle.Bold)
        Me.lblHealthBadge.Cursor = Cursors.Hand
        Me.lblHealthBadge.UseMnemonic = False
        Me.lblHealthBadge.Text = "[OK] Health"
        Me.lblHealthBadge.AccessibleName = "Portfolio Health Hub status badge"
        Me.tipMain.SetToolTip(Me.lblHealthBadge, "Click to open Portfolio Health Hub")

        Me.pnlBanner.Controls.Add(Me.lblNextCandidate)
        Me.pnlBanner.Controls.Add(Me.lblHealthBadge)
        Me.pnlBanner.Controls.Add(Me.btnTheme)
        Me.pnlBanner.Controls.Add(Me.lblStatus)

        ' --- splitMain ---
        Me.splitMain.Name = "splitMain"
        Me.splitMain.Dock = DockStyle.Fill
        Me.splitMain.Size = New Size(1600, 560)
        Me.splitMain.SplitterDistance = 896
        Me.splitMain.SplitterWidth = 5

        ' --- Left: the queue-file commands, listed by the Queue menu of the steer row ---
        Me.btnArrange.Name = "btnArrange"
        Me.btnArrange.Text = "⇅ &Sort Queue"
        Me.btnArrange.AccessibleName = "Sort Queue File"
        Me.tipMain.SetToolTip(Me.btnArrange, "Sorts the portfolio queue file to match project priority order and dependencies ('pq arrange')")

        Me.btnDryRun.Name = "btnDryRun"
        Me.btnDryRun.Text = "🔍 &Preview Plan"
        Me.btnDryRun.AccessibleName = "Preview execution plan"
        Me.tipMain.SetToolTip(Me.btnDryRun, "Opens a readable preview window showing which tickets workers will pick next without starting any work ('pq dry-run')")

        Me.btnOpenQueue.Name = "btnOpenQueue"
        Me.btnOpenQueue.Text = "📝 &Open Portfolio Queue"
        Me.btnOpenQueue.AccessibleName = "Open Portfolio Queue"
        Me.tipMain.SetToolTip(Me.btnOpenQueue, "Syncs and opens PORTFOLIO_QUEUE.md in system default editor ('pq queue')")

        ' Steer Toolbar
        Me.pnlSteer.Name = "pnlSteer"
        Me.pnlSteer.Dock = DockStyle.Top
        Me.pnlSteer.AutoSize = True
        Me.pnlSteer.AutoSizeMode = AutoSizeMode.GrowAndShrink
        Me.pnlSteer.WrapContents = True
        Me.pnlSteer.Padding = New Padding(8, 4, 8, 4)

        Me.txtSteer.Name = "txtSteer"
        Me.txtSteer.Size = New Size(210, 26)
        Me.txtSteer.PlaceholderText = "Ticket or project"
        Me.txtSteer.Margin = New Padding(0, 5, 6, 4)
        Me.txtSteer.AccessibleName = "Steer Target Input"
        Me.tipMain.SetToolTip(Me.txtSteer, "Enter project key (e.g. 'fms-web') or ticket token (e.g. 'fms-web:S0028')")

        Me.btnPin.Name = "btnPin"
        Me.btnPin.Text = "&Pin Top"
        Me.btnPin.AutoSize = True
        Me.btnPin.MinimumSize = New Size(68, 32)
        Me.btnPin.Margin = New Padding(0, 2, 4, 2)
        Me.btnPin.AccessibleName = "Pin ticket to top"
        Me.tipMain.SetToolTip(Me.btnPin, "Pins ticket to the top of its project in PORTFOLIO_QUEUE.md (or top of the whole queue in list order; 'pq pin <target>')")

        Me.btnRunNow.Name = "btnRunNow"
        Me.btnRunNow.Text = "R&un now"
        Me.btnRunNow.AutoSize = True
        Me.btnRunNow.MinimumSize = New Size(76, 32)
        Me.btnRunNow.Margin = New Padding(0, 2, 4, 2)
        Me.btnRunNow.AccessibleName = "Run named ticket now"
        Me.tipMain.SetToolTip(Me.btnRunNow, "Runs exactly this ticket now, whatever its rank, one pass, then stops ('pq start -Ticket <repo:ticket>'). Needs 'repo:ticket', or a ticket id with a project selected. A hold line in PORTFOLIO_QUEUE.md does not stop it; occupancy, locks, limits and STOP still do.")

        Me.btnHold.Name = "btnHold"
        Me.btnHold.Text = "&Hold"
        Me.btnHold.AutoSize = True
        Me.btnHold.MinimumSize = New Size(56, 32)
        Me.btnHold.Margin = New Padding(0, 2, 4, 2)
        Me.btnHold.AccessibleName = "Hold ticket or project"
        Me.tipMain.SetToolTip(Me.btnHold, "Marks ticket or project as held ('pq hold <target>')")

        Me.btnRelease.Name = "btnRelease"
        Me.btnRelease.Text = "Re&lease"
        Me.btnRelease.AutoSize = True
        Me.btnRelease.MinimumSize = New Size(68, 32)
        Me.btnRelease.Margin = New Padding(0, 2, 4, 2)
        Me.btnRelease.AccessibleName = "Release held ticket or project"
        Me.tipMain.SetToolTip(Me.btnRelease, "Removes hold from ticket or project ('pq release <target>')")

        Me.btnUp.Name = "btnUp"
        Me.btnUp.Text = "▲"
        Me.btnUp.Size = New Size(34, 32)
        Me.btnUp.Margin = New Padding(0, 2, 4, 2)
        Me.btnUp.AccessibleName = "Move project up in rank"
        Me.tipMain.SetToolTip(Me.btnUp, "Moves selected project higher in rank order")

        Me.btnDown.Name = "btnDown"
        Me.btnDown.Text = "▼"
        Me.btnDown.Size = New Size(34, 32)
        Me.btnDown.Margin = New Padding(0, 2, 0, 2)
        Me.btnDown.AccessibleName = "Move project down in rank"
        Me.tipMain.SetToolTip(Me.btnDown, "Moves selected project lower in rank order")

        Me.btnQueueMenu.Name = "btnQueueMenu"
        Me.btnQueueMenu.Text = "&Queue ▾"
        Me.btnQueueMenu.AutoSize = True
        Me.btnQueueMenu.MinimumSize = New Size(76, 32)
        Me.btnQueueMenu.Margin = New Padding(12, 2, 0, 2)
        Me.btnQueueMenu.AccessibleName = "Queue file commands"
        Me.btnQueueMenu.AccessibleRole = AccessibleRole.ButtonMenu
        Me.tipMain.SetToolTip(Me.btnQueueMenu, "Sort, preview or open the portfolio queue")

        Me.pnlSteer.Controls.AddRange({Me.txtSteer, Me.btnPin, Me.btnRunNow, Me.btnHold, Me.btnRelease, Me.btnUp, Me.btnDown, Me.btnQueueMenu})

        ' Inline notice shown when Pin Top targets a lower-ranked project under project-rank order
        Me.pnlPinNotice.Name = "pnlPinNotice"
        Me.pnlPinNotice.Dock = DockStyle.Top
        Me.pnlPinNotice.AutoSize = True
        Me.pnlPinNotice.AutoSizeMode = AutoSizeMode.GrowAndShrink
        Me.pnlPinNotice.ColumnCount = 2
        Me.pnlPinNotice.RowCount = 1
        Me.pnlPinNotice.ColumnStyles.Add(New ColumnStyle(SizeType.Percent, 100.0F))
        Me.pnlPinNotice.ColumnStyles.Add(New ColumnStyle(SizeType.AutoSize))
        Me.pnlPinNotice.RowStyles.Add(New RowStyle(SizeType.AutoSize))
        Me.pnlPinNotice.Padding = New Padding(8, 5, 8, 5)
        Me.pnlPinNotice.Visible = False

        Me.lblPinNotice.Name = "lblPinNotice"
        Me.lblPinNotice.Dock = DockStyle.Fill
        Me.lblPinNotice.AutoSize = True
        Me.lblPinNotice.UseMnemonic = False
        Me.lblPinNotice.Margin = New Padding(0, 3, 8, 3)

        Me.btnDismissPinNotice.Name = "btnDismissPinNotice"
        Me.btnDismissPinNotice.Text = "Dismiss"
        Me.btnDismissPinNotice.AutoSize = True
        Me.btnDismissPinNotice.AutoSizeMode = AutoSizeMode.GrowAndShrink
        Me.btnDismissPinNotice.MinimumSize = New Size(68, 26)
        Me.btnDismissPinNotice.Anchor = AnchorStyles.Top Or AnchorStyles.Right
        Me.btnDismissPinNotice.Margin = Padding.Empty
        Me.btnDismissPinNotice.AccessibleName = "Dismiss pin order notice"
        Me.tipMain.SetToolTip(Me.btnDismissPinNotice, "Hides this notice")

        Me.pnlPinNotice.Controls.Add(Me.lblPinNotice, 0, 0)
        Me.pnlPinNotice.Controls.Add(Me.btnDismissPinNotice, 1, 0)

        ' DataGridView Repos
        Me.dgvRepos.Name = "dgvRepos"
        Me.dgvRepos.Dock = DockStyle.Fill
        Me.dgvRepos.AllowUserToAddRows = False
        Me.dgvRepos.AllowUserToDeleteRows = False
        Me.dgvRepos.ReadOnly = True
        Me.dgvRepos.SelectionMode = DataGridViewSelectionMode.FullRowSelect
        Me.dgvRepos.RowHeadersVisible = False

        ' The queue file's ticket rows, one tab beside the projects: a double-click opens the ticket's spec
        Me.dgvQueue.Name = "dgvQueue"
        Me.dgvQueue.Dock = DockStyle.Fill
        Me.dgvQueue.AllowUserToAddRows = False
        Me.dgvQueue.AllowUserToDeleteRows = False
        Me.dgvQueue.ReadOnly = True
        Me.dgvQueue.SelectionMode = DataGridViewSelectionMode.FullRowSelect
        Me.dgvQueue.RowHeadersVisible = False

        Me.pnlTabHeaderProjects.Name = "pnlTabHeaderProjects"
        Me.pnlTabHeaderProjects.Dock = DockStyle.Top
        Me.pnlTabHeaderProjects.Height = 30
        Me.pnlTabHeaderProjects.Padding = New Padding(6, 2, 6, 2)
        Me.btnPopoutProjects.Name = "btnPopoutProjects"
        Me.btnPopoutProjects.Text = "↗ New window"
        Me.btnPopoutProjects.Dock = DockStyle.Right
        Me.btnPopoutProjects.AutoSize = True
        Me.btnPopoutProjects.AutoSizeMode = AutoSizeMode.GrowAndShrink
        Me.btnPopoutProjects.MinimumSize = New Size(96, 24)
        Me.btnPopoutProjects.Padding = New Padding(6, 0, 6, 0)
        Me.btnPopoutProjects.AccessibleName = "Open Projects in new window"
        Me.btnPopoutProjects.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnPopoutProjects, "Opens Projects in a separate resizable window with live updates")
        Me.pnlTabHeaderProjects.Controls.Add(Me.btnPopoutProjects)

        Me.pnlTabHeaderQueue.Name = "pnlTabHeaderQueue"
        Me.pnlTabHeaderQueue.Dock = DockStyle.Top
        Me.pnlTabHeaderQueue.Height = 30
        Me.pnlTabHeaderQueue.Padding = New Padding(6, 2, 6, 2)
        Me.btnPopoutQueue.Name = "btnPopoutQueue"
        Me.btnPopoutQueue.Text = "↗ New window"
        Me.btnPopoutQueue.Dock = DockStyle.Right
        Me.btnPopoutQueue.AutoSize = True
        Me.btnPopoutQueue.AutoSizeMode = AutoSizeMode.GrowAndShrink
        Me.btnPopoutQueue.MinimumSize = New Size(96, 24)
        Me.btnPopoutQueue.Padding = New Padding(6, 0, 6, 0)
        Me.btnPopoutQueue.AccessibleName = "Open Queue in new window"
        Me.btnPopoutQueue.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnPopoutQueue, "Opens Queue in a separate resizable window with live updates")
        Me.pnlTabHeaderQueue.Controls.Add(Me.btnPopoutQueue)

        Me.tabProjects.Name = "tabProjects"
        Me.tabProjects.Text = "Projects"
        Me.tabProjects.Controls.Add(Me.dgvRepos)
        Me.tabProjects.Controls.Add(Me.pnlTabHeaderProjects)

        Me.tabQueue.Name = "tabQueue"
        Me.tabQueue.Text = "Queue"
        Me.tabQueue.ToolTipText = "PORTFOLIO_QUEUE.md as the runner reads it, held rows last; double-click a ticket row to open its spec"
        Me.tabQueue.Controls.Add(Me.dgvQueue)
        Me.tabQueue.Controls.Add(Me.pnlTabHeaderQueue)

        Me.tabLeft.Name = "tabLeft"
        Me.tabLeft.Dock = DockStyle.Fill
        Me.tabLeft.ShowToolTips = True
        Me.tabLeft.TabPages.AddRange({Me.tabProjects, Me.tabQueue})

        Me.splitMain.Panel1.Controls.Add(Me.tabLeft)
        Me.splitMain.Panel1.Controls.Add(Me.pnlPinNotice)
        Me.splitMain.Panel1.Controls.Add(Me.pnlSteer)

        ' --- Right: Live Monitor ---
        Me.splitRightMonitor.Name = "splitRightMonitor"
        Me.splitRightMonitor.Dock = DockStyle.Fill
        Me.splitRightMonitor.Orientation = Orientation.Horizontal
        Me.splitRightMonitor.Size = New Size(699, 560)
        Me.splitRightMonitor.SplitterDistance = 160
        Me.splitRightMonitor.SplitterWidth = 5

        ' Upper Right: Workers
        Me.pnlWorkersHeader.Name = "pnlWorkersHeader"
        Me.pnlWorkersHeader.Dock = DockStyle.Top
        Me.pnlWorkersHeader.Height = 32
        Me.pnlWorkersHeader.Padding = New Padding(8, 4, 8, 4)
        Me.lblWorkers.Name = "lblWorkers"
        Me.lblWorkers.Text = "Active Workers"
        Me.lblWorkers.Font = New Font("Segoe UI", 9.0F, FontStyle.Bold)
        Me.lblWorkers.Dock = DockStyle.Fill
        Me.lblWorkers.TextAlign = ContentAlignment.MiddleLeft
        Me.tipMain.SetToolTip(Me.lblWorkers, "Live robot workers currently running passes (source: run/worker-*.json)")
        Me.btnStopWorker.Name = "btnStopWorker"
        Me.btnStopWorker.Text = "⏹ Stop after ticket"
        Me.btnStopWorker.UseMnemonic = False
        Me.btnStopWorker.Dock = DockStyle.Right
        Me.btnStopWorker.AutoSize = True
        Me.btnStopWorker.AutoSizeMode = AutoSizeMode.GrowAndShrink
        Me.btnStopWorker.MinimumSize = New Size(138, 24)
        Me.btnStopWorker.Padding = New Padding(6, 0, 6, 0)
        Me.btnStopWorker.Enabled = False
        Me.btnStopWorker.AccessibleName = "Stop selected worker after current ticket"
        Me.btnStopWorker.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnStopWorker, "Select an active worker row to let it finish its current ticket and exit without taking another one ('pq stop -Worker <slot> -Level drain')")
        Me.pnlWorkersHeaderGap.Name = "pnlWorkersHeaderGap"
        Me.pnlWorkersHeaderGap.Dock = DockStyle.Right
        Me.pnlWorkersHeaderGap.Width = 6
        Me.pnlWorkersHeaderGap.BackColor = Color.Transparent
        Me.btnPopoutWorkers.Name = "btnPopoutWorkers"
        Me.btnPopoutWorkers.Text = "↗ New window"
        Me.btnPopoutWorkers.Dock = DockStyle.Right
        Me.btnPopoutWorkers.AutoSize = True
        Me.btnPopoutWorkers.AutoSizeMode = AutoSizeMode.GrowAndShrink
        Me.btnPopoutWorkers.MinimumSize = New Size(96, 24)
        Me.btnPopoutWorkers.Padding = New Padding(6, 0, 6, 0)
        Me.btnPopoutWorkers.AccessibleName = "Open Active Workers in new window"
        Me.btnPopoutWorkers.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnPopoutWorkers, "Opens Active Workers in a separate resizable window with live updates")
        Me.pnlWorkersHeader.Controls.Add(Me.lblWorkers)
        Me.pnlWorkersHeader.Controls.Add(Me.btnStopWorker)
        Me.pnlWorkersHeader.Controls.Add(Me.pnlWorkersHeaderGap)
        Me.pnlWorkersHeader.Controls.Add(Me.btnPopoutWorkers)

        Me.dgvWorkers.Name = "dgvWorkers"
        Me.dgvWorkers.Dock = DockStyle.Fill
        Me.dgvWorkers.AllowUserToAddRows = False
        Me.dgvWorkers.AllowUserToDeleteRows = False
        Me.dgvWorkers.ReadOnly = True
        Me.dgvWorkers.SelectionMode = DataGridViewSelectionMode.FullRowSelect
        Me.dgvWorkers.RowHeadersVisible = False

        Me.splitRightMonitor.Panel1.Controls.Add(Me.dgvWorkers)
        Me.splitRightMonitor.Panel1.Controls.Add(Me.pnlWorkersHeader)

        ' Lower Right: Passes
        Me.pnlPassesHeader.Name = "pnlPassesHeader"
        Me.pnlPassesHeader.Dock = DockStyle.Top
        Me.pnlPassesHeader.Height = 32
        Me.pnlPassesHeader.Padding = New Padding(8, 4, 8, 4)
        Me.lblPasses.Name = "lblPasses"
        Me.lblPasses.Text = "Recent Passes"
        Me.lblPasses.Font = New Font("Segoe UI", 9.0F, FontStyle.Bold)
        Me.lblPasses.Dock = DockStyle.Fill
        Me.lblPasses.TextAlign = ContentAlignment.MiddleLeft
        Me.tipMain.SetToolTip(Me.lblPasses, "Most recent finished worker passes (source: runs.jsonl)")
        Me.btnPopoutPasses.Name = "btnPopoutPasses"
        Me.btnPopoutPasses.Text = "↗ New window"
        Me.btnPopoutPasses.Dock = DockStyle.Right
        Me.btnPopoutPasses.AutoSize = True
        Me.btnPopoutPasses.AutoSizeMode = AutoSizeMode.GrowAndShrink
        Me.btnPopoutPasses.MinimumSize = New Size(96, 24)
        Me.btnPopoutPasses.Padding = New Padding(6, 0, 6, 0)
        Me.btnPopoutPasses.AccessibleName = "Open Recent Passes in new window"
        Me.btnPopoutPasses.AccessibleRole = AccessibleRole.PushButton
        Me.tipMain.SetToolTip(Me.btnPopoutPasses, "Opens Recent Passes in a separate resizable window with live updates")
        Me.pnlPassesHeader.Controls.Add(Me.lblPasses)
        Me.pnlPassesHeader.Controls.Add(Me.btnPopoutPasses)

        Me.dgvPasses.Name = "dgvPasses"
        Me.dgvPasses.Dock = DockStyle.Fill
        Me.dgvPasses.AllowUserToAddRows = False
        Me.dgvPasses.AllowUserToDeleteRows = False
        Me.dgvPasses.ReadOnly = True
        Me.dgvPasses.SelectionMode = DataGridViewSelectionMode.FullRowSelect
        Me.dgvPasses.RowHeadersVisible = False

        Me.splitRightMonitor.Panel2.Controls.Add(Me.dgvPasses)
        Me.splitRightMonitor.Panel2.Controls.Add(Me.pnlPassesHeader)

        Me.splitMain.Panel2.Controls.Add(Me.splitRightMonitor)

        ' --- pnlBottom (Console) ---
        Me.pnlBottom.Name = "pnlBottom"
        Me.pnlBottom.Dock = DockStyle.Bottom
        Me.pnlBottom.Height = 180
        Me.pnlBottom.MinimumSize = New Size(0, 36)
        Me.pnlBottom.Padding = New Padding(8, 4, 8, 6)

        ' --- splBottom (Splitter to resize console) ---
        Me.splBottom.Name = "splBottom"
        Me.splBottom.Dock = DockStyle.Bottom
        Me.splBottom.Height = 6
        Me.splBottom.Cursor = Cursors.HSplit
        Me.splBottom.MinSize = 36
        Me.splBottom.MinExtra = 200

        Me.pnlBottomBar.Name = "pnlBottomBar"
        Me.pnlBottomBar.Dock = DockStyle.Top
        Me.pnlBottomBar.Height = 36

        Me.pnlBottomControls.Name = "pnlBottomControls"
        Me.pnlBottomControls.Dock = DockStyle.Fill
        Me.pnlBottomControls.FlowDirection = FlowDirection.LeftToRight
        Me.pnlBottomControls.WrapContents = False
        Me.pnlBottomControls.Padding = New Padding(2, 2, 6, 2)

        Me.pnlDaemonHealth.Name = "pnlDaemonHealth"
        Me.pnlDaemonHealth.Dock = DockStyle.Right
        Me.pnlDaemonHealth.AutoSize = True
        Me.pnlDaemonHealth.AutoSizeMode = AutoSizeMode.GrowAndShrink
        Me.pnlDaemonHealth.Padding = New Padding(6, 5, 4, 5)

        Me.lblDaemonHealth.Name = "lblDaemonHealth"
        Me.lblDaemonHealth.Dock = DockStyle.Fill
        Me.lblDaemonHealth.AutoSize = True
        Me.lblDaemonHealth.MinimumSize = New Size(124, 24)
        Me.lblDaemonHealth.Padding = New Padding(8, 2, 8, 2)
        Me.lblDaemonHealth.TextAlign = ContentAlignment.MiddleCenter
        Me.lblDaemonHealth.Font = New Font("Segoe UI", 8.5F, FontStyle.Bold)
        Me.lblDaemonHealth.UseMnemonic = False
        Me.lblDaemonHealth.Text = "↻ Syncing"
        Me.lblDaemonHealth.AccessibleName = "Daemon connection health"
        Me.tipMain.SetToolTip(Me.lblDaemonHealth, "Connecting to the background control daemon..")

        Me.pnlDaemonHealth.Controls.Add(Me.lblDaemonHealth)

        Me.btnToggleConsole.Name = "btnToggleConsole"
        Me.btnToggleConsole.Text = "▼ Console"
        Me.btnToggleConsole.Size = New Size(95, 30)
        Me.btnToggleConsole.Margin = New Padding(0, 1, 6, 1)
        Me.btnToggleConsole.AccessibleName = "Toggle Console Visibility"
        Me.tipMain.SetToolTip(Me.btnToggleConsole, "Expands or collapses the CLI console output pane")

        Me.chkAutoRefresh.Name = "chkAutoRefresh"
        Me.chkAutoRefresh.Text = "Live updates"
        Me.chkAutoRefresh.Checked = True
        Me.chkAutoRefresh.AutoSize = True
        Me.chkAutoRefresh.Margin = New Padding(4, 7, 8, 1)
        Me.tipMain.SetToolTip(Me.chkAutoRefresh, "Applies pushed live updates from the background control daemon automatically (uncheck to pause live updates and use F5 manually)")

        Me.btnRefreshNow.Name = "btnRefreshNow"
        Me.btnRefreshNow.Text = "↻ &Refresh (F5)"
        Me.btnRefreshNow.Size = New Size(115, 30)
        Me.btnRefreshNow.Margin = New Padding(0, 1, 6, 1)
        Me.btnRefreshNow.AccessibleName = "Refresh All Data"
        Me.tipMain.SetToolTip(Me.btnRefreshNow, "Syncs portfolio state on demand through the background control daemon (F5)")

        Me.btnClearConsole.Name = "btnClearConsole"
        Me.btnClearConsole.Text = "Clear"
        Me.btnClearConsole.Size = New Size(65, 30)
        Me.btnClearConsole.Margin = New Padding(0, 1, 6, 1)
        Me.btnClearConsole.AccessibleName = "Clear console log"
        Me.tipMain.SetToolTip(Me.btnClearConsole, "Clears current console output buffer")

        Me.btnCopyConsole.Name = "btnCopyConsole"
        Me.btnCopyConsole.Text = "Copy"
        Me.btnCopyConsole.Size = New Size(65, 30)
        Me.btnCopyConsole.Margin = New Padding(0, 1, 8, 1)
        Me.btnCopyConsole.AccessibleName = "Copy console log"
        Me.tipMain.SetToolTip(Me.btnCopyConsole, "Copies entire console log to clipboard")

        Me.chkKeepDaemonAlive.Name = "chkKeepDaemonAlive"
        Me.chkKeepDaemonAlive.Text = "Keep daemon alive"
        Me.chkKeepDaemonAlive.Checked = False
        Me.chkKeepDaemonAlive.AutoSize = True
        Me.chkKeepDaemonAlive.Margin = New Padding(4, 7, 10, 1)
        Me.chkKeepDaemonAlive.AccessibleName = "Keep background daemon alive after closing PQShell"
        Me.tipMain.SetToolTip(Me.chkKeepDaemonAlive, "Keeps the local control daemon running after the last window closes for instant reconnect, tray alerts, and companion access")

        Me.lblPqPath.Name = "lblPqPath"
        Me.lblPqPath.AutoSize = True
        Me.lblPqPath.Margin = New Padding(4, 8, 4, 1)
        Me.lblPqPath.Text = "Portfolio paths (hover)"
        Me.tipMain.SetToolTip(Me.lblPqPath, "Hover to view the PQ script and portfolio root paths")

        Me.pnlBottomControls.Controls.AddRange({Me.btnToggleConsole, Me.chkAutoRefresh, Me.btnRefreshNow, Me.btnClearConsole, Me.btnCopyConsole, Me.chkKeepDaemonAlive, Me.lblPqPath})
        Me.pnlBottomBar.Controls.Add(Me.pnlBottomControls)
        Me.pnlBottomBar.Controls.Add(Me.pnlDaemonHealth)

        Me.txtConsole.Name = "txtConsole"
        Me.txtConsole.Dock = DockStyle.Fill
        Me.txtConsole.Multiline = True
        Me.txtConsole.ReadOnly = True
        Me.txtConsole.ScrollBars = ScrollBars.Vertical
        Me.txtConsole.Font = New Font("Consolas", 9.0F)
        Me.txtConsole.BorderStyle = BorderStyle.None

        Me.pnlBottom.Controls.Add(Me.txtConsole)
        Me.pnlBottom.Controls.Add(Me.pnlBottomBar)
        Me.pnlBottomBar.SendToBack()

        ' Form Setup
        Me.AutoScaleDimensions = New SizeF(7.0F, 15.0F)
        Me.AutoScaleMode = AutoScaleMode.Font
        Me.ClientSize = New Size(1600, 860)
        Me.MinimumSize = New Size(1000, 600)
        Me.Text = "PQ Control Panel - Portfolio Queue Shell"
        Me.Font = New Font("Segoe UI", 9.0F)
        Me.StartPosition = FormStartPosition.CenterScreen
        Me.KeyPreview = True

        Me.Controls.Add(Me.splitMain)
        Me.Controls.Add(Me.splBottom)
        Me.Controls.Add(Me.pnlBottom)
        Me.Controls.Add(Me.pnlBanner)
        Me.Controls.Add(Me.pnlTopActions)

        ' Tab Index sequence per APP-BEHAVIOUR Rule 8
        Me.btnStartLoop.TabIndex = 0
        Me.btnStartMore.TabIndex = 1
        Me.btnStop.TabIndex = 2
        Me.btnKill.TabIndex = 3
        Me.btnPause.TabIndex = 4
        Me.btnResume.TabIndex = 5
        Me.btnAnswer.TabIndex = 6
        Me.btnNewSpec.TabIndex = 7
        Me.btnProblems.TabIndex = 8
        Me.btnReport.TabIndex = 9
        Me.btnCharts.TabIndex = 10
        Me.btnStats.TabIndex = 11
        Me.btnProviders.TabIndex = 12
        Me.btnLimits.TabIndex = 13
        Me.btnSessions.TabIndex = 14
        Me.btnLauncher.TabIndex = 15
        Me.btnWorkspaces.TabIndex = 16
        Me.btnPalette.TabIndex = 17
        Me.btnMore.TabIndex = 18
        Me.btnTheme.TabIndex = 19
        Me.txtSteer.TabIndex = 13
        Me.btnPin.TabIndex = 14
        Me.btnRunNow.TabIndex = 15
        Me.btnHold.TabIndex = 16
        Me.btnRelease.TabIndex = 17
        Me.btnUp.TabIndex = 18
        Me.btnDown.TabIndex = 19
        Me.btnQueueMenu.TabIndex = 19
        Me.tabLeft.TabIndex = 20
        Me.dgvRepos.TabIndex = 0
        Me.dgvQueue.TabIndex = 0
        Me.dgvWorkers.TabIndex = 21
        Me.dgvPasses.TabIndex = 22
        Me.btnToggleConsole.TabIndex = 23
        Me.chkAutoRefresh.TabIndex = 24
        Me.btnRefreshNow.TabIndex = 25
        Me.btnClearConsole.TabIndex = 26
        Me.btnCopyConsole.TabIndex = 27
        Me.chkKeepDaemonAlive.TabIndex = 28
        Me.txtConsole.TabIndex = 29

        Me.splitMain.Panel1.ResumeLayout(False)
        Me.splitMain.Panel2.ResumeLayout(False)
        CType(Me.splitMain, System.ComponentModel.ISupportInitialize).EndInit()
        Me.splitMain.ResumeLayout(False)

        Me.splitRightMonitor.Panel1.ResumeLayout(False)
        Me.splitRightMonitor.Panel2.ResumeLayout(False)
        CType(Me.splitRightMonitor, System.ComponentModel.ISupportInitialize).EndInit()
        Me.splitRightMonitor.ResumeLayout(False)

        CType(Me.dgvRepos, System.ComponentModel.ISupportInitialize).EndInit()
        CType(Me.dgvQueue, System.ComponentModel.ISupportInitialize).EndInit()
        CType(Me.dgvWorkers, System.ComponentModel.ISupportInitialize).EndInit()
        CType(Me.dgvPasses, System.ComponentModel.ISupportInitialize).EndInit()
        Me.ResumeLayout(False)
        Me.PerformLayout()
    End Sub
End Class
